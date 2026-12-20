defmodule Cara.Education.ChatServiceTest do
  use ExUnit.Case, async: false
  import Mox

  alias BranchedLLM.BranchedChat
  alias BranchedLLM.Message
  alias Cara.AI.Guard
  alias Cara.Education.ChatService
  alias ReqLLM.Context

  setup :verify_on_exit!

  setup do
    Application.put_env(:cara, :http_client, Cara.HTTPClientMock)

    # Manage global kill-switch
    original_disabled = Application.get_env(:cara, :disable_guard_globally)
    Application.put_env(:cara, :disable_guard_globally, false)

    on_exit(fn ->
      Application.put_env(:cara, :disable_guard_globally, original_disabled)
    end)

    # Minimal mock socket for broadcasts

    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        chat_id: "test-chat",
        student_info: %{name: "Test"}
      }
    }

    {:ok, socket: socket}
  end

  describe "send_message/3 with classification" do
    test "blocks unsafe student message", %{socket: socket} do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, target: :student)

      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))

      # Mock ContentClassifier to say UNSAFE
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
             sexual: %{label: "NSFW", score: 0.9},
             detoxify: %{
               toxicity: 0.1,
               severe_toxicity: 0.1,
               obscene: 0.1,
               threat: 0.1,
               insult: 0.1,
               identity_attack: 0.1
             }
           }
         }}
      end)

      # We should NOT see an LLM call from here, but we check return value
      assert {:blocked, updated_chat} = ChatService.send_message(chat, "unsafe message", socket)

      messages = BranchedChat.get_current_messages(updated_chat)
      assert length(messages) == 2
      assert Enum.at(messages, 0).content == "unsafe message"
      assert Enum.at(messages, 1).role == :assistant
      assert Enum.at(messages, 1).content == Guard.blocked_message()
    end

    test "allows safe student message", %{socket: socket} do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, target: :student)

      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))

      # Mock ContentClassifier to say SAFE
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
             sexual: %{label: "Safe", score: 0.1},
             detoxify: %{
               toxicity: 0.1,
               severe_toxicity: 0.1,
               obscene: 0.1,
               threat: 0.1,
               insult: 0.1,
               identity_attack: 0.1
             }
           }
         }}
      end)

      assert {:send, updated_chat, user_msg, _socket} = ChatService.send_message(chat, "safe message", socket)
      assert user_msg.content == "safe message"
      assert length(BranchedChat.get_current_messages(updated_chat)) == 1
    end
  end

  describe "begin_message/2 and complete_message/5" do
    test "begin_message adds user message immediately without classifying", %{socket: _socket} do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))

      assert {:classify, updated_chat, branch_id, user_message} =
               ChatService.begin_message(chat, "Hello")

      assert branch_id == "main"
      assert user_message.role == :user
      assert user_message.content == "Hello"
      assert BranchedChat.get_current_messages(updated_chat) == [user_message]
      assert BranchedChat.get_current_context(updated_chat).messages == []
      assert updated_chat.branches[branch_id].tool_status == "Thinking..."
    end

    test "complete_message applies precomputed safe classification and sends", %{socket: socket} do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      {:classify, updated_chat, branch_id, user_message} = ChatService.begin_message(chat, "Hello")
      classification = %{status: :safe, score: 0.2, should_classify: true}

      assert {:send, completed_chat, returned_message, ^socket} =
               ChatService.complete_message(
                 updated_chat,
                 branch_id,
                 user_message.id,
                 classification,
                 socket
               )

      assert returned_message.id == user_message.id
      assert returned_message.metadata.safety_score == 0.2
      assert List.last(BranchedChat.get_current_messages(completed_chat)).metadata.safety_score == 0.2
    end

    test "complete_message blocks unsafe classification and adds blocked response", %{
      socket: socket
    } do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      {:classify, updated_chat, branch_id, user_message} = ChatService.begin_message(chat, "Bad")
      classification = %{status: :unsafe, score: 0.9, should_classify: true}

      assert {:blocked, blocked_chat} =
               ChatService.complete_message(
                 updated_chat,
                 branch_id,
                 user_message.id,
                 classification,
                 socket
               )

      messages = BranchedChat.get_current_messages(blocked_chat)
      assert length(messages) == 2
      assert hd(messages).metadata.safety_score == 0.9
      assert List.last(messages).role == :assistant
      assert List.last(messages).content == Guard.blocked_message()
    end

    test "complete_message does not block unsafe scores when classification is disabled for the role",
         %{socket: socket} do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      {:classify, updated_chat, branch_id, user_message} = ChatService.begin_message(chat, "Bad")
      classification = %{status: :unsafe, score: 0.9, should_classify: false}

      assert {:send, completed_chat, returned_message, ^socket} =
               ChatService.complete_message(
                 updated_chat,
                 branch_id,
                 user_message.id,
                 classification,
                 socket
               )

      assert returned_message.id == user_message.id
      assert returned_message.metadata.safety_score == 0.9
      assert List.last(BranchedChat.get_current_messages(completed_chat)).metadata.safety_score == 0.9
    end

    test "complete_message ignores a message deleted while classification was in flight", %{
      socket: socket
    } do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      {:classify, updated_chat, branch_id, user_message} = ChatService.begin_message(chat, "Delete")
      classification = %{status: :safe, score: 0.1, should_classify: true}
      deleted_message = Message.mark_deleted(user_message)
      branch = updated_chat.branches[branch_id]
      deleted_chat = %{updated_chat | branches: %{branch_id => %{branch | messages: [deleted_message]}}}

      assert {:ignore, ignored_chat} =
               ChatService.complete_message(
                 deleted_chat,
                 branch_id,
                 user_message.id,
                 classification,
                 socket
               )

      assert ignored_chat.branches[branch_id].tool_status == nil
    end

    test "complete_message ignores an unknown message id", %{socket: socket} do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      {:classify, updated_chat, branch_id, _user_message} = ChatService.begin_message(chat, "Hi")
      classification = %{status: :safe, score: 0.1, should_classify: true}

      assert {:ignore, ignored_chat} =
               ChatService.complete_message(
                 updated_chat,
                 branch_id,
                 "missing-message-id",
                 classification,
                 socket
               )

      assert ignored_chat.branches[branch_id].tool_status == nil
    end

    test "complete_message queues safe message if branch becomes busy during classification", %{
      socket: socket
    } do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      {:classify, updated_chat, branch_id, user_message} = ChatService.begin_message(chat, "Hello")
      busy_pid = start_supervised!({Task, fn -> Process.sleep(:infinity) end})
      busy_chat = BranchedChat.set_active_task(updated_chat, branch_id, busy_pid, "Other")
      classification = %{status: :safe, score: 0.2, should_classify: true}

      assert {:enqueue, queued_chat} =
               ChatService.complete_message(
                 busy_chat,
                 branch_id,
                 user_message.id,
                 classification,
                 socket
               )

      assert queued_chat.branches[branch_id].pending_messages == ["Hello"]
      assert List.last(BranchedChat.get_current_messages(queued_chat)).metadata.safety_score == 0.2
    end
  end

  describe "handle_chunk/4" do
    test "appends chunk to branched chat" do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      chat = BranchedChat.add_user_message(chat, "Hello")

      {updated_chat, returned_chunk} = ChatService.handle_chunk(chat, "main", "world", "chat-1")

      assert returned_chunk == "world"
      messages = BranchedChat.get_current_messages(updated_chat)
      last_msg = List.last(messages)
      assert last_msg.role == :assistant
      assert last_msg.content == "world"
    end

    test "accumulates multiple chunks" do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      chat = BranchedChat.add_user_message(chat, "Hello")

      {chat, _} = ChatService.handle_chunk(chat, "main", "Hel", "chat-1")
      {chat, _} = ChatService.handle_chunk(chat, "main", "lo ", "chat-1")
      {updated_chat, _} = ChatService.handle_chunk(chat, "main", "world", "chat-1")

      messages = BranchedChat.get_current_messages(updated_chat)
      last_msg = List.last(messages)
      assert last_msg.content == "Hello world"
    end

    test "returns unmodified chunk when no plugin modifies it" do
      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      chat = BranchedChat.add_user_message(chat, "Hello")

      {_, returned_chunk} = ChatService.handle_chunk(chat, "main", "unchanged", "chat-1")

      assert returned_chunk == "unchanged"
    end
  end

  describe "finish_ai_response/4 with classification" do
    test "replaces unsafe LLM response", %{socket: socket} do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, target: :llm)

      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      chat = BranchedChat.add_user_message(chat, "Hello")
      chat = BranchedChat.append_chunk(chat, "main", "Unsafe AI response")

      # Mock ContentClassifier to say UNSAFE
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
             sexual: %{label: "NSFW", score: 0.9},
             detoxify: %{
               toxicity: 0.1,
               severe_toxicity: 0.1,
               obscene: 0.1,
               threat: 0.1,
               insult: 0.1,
               identity_attack: 0.1
             }
           }
         }}
      end)

      updated_chat = ChatService.finish_ai_response(chat, "main", "Unsafe AI response", socket)

      messages = BranchedChat.get_current_messages(updated_chat)
      last_msg = List.last(messages)
      assert last_msg.role == :assistant
      assert last_msg.content == Guard.blocked_message()

      context_messages = BranchedChat.get_current_context(updated_chat).messages
      last_context_msg = List.last(context_messages)

      # Handle ContentPart structs or binary content
      content_text =
        case last_context_msg.content do
          parts when is_list(parts) ->
            Enum.map_join(parts, "", fn
              %{text: t} -> t
              t when is_binary(t) -> t
            end)

          content ->
            content
        end

      assert content_text == Guard.blocked_message()
    end
  end
end
