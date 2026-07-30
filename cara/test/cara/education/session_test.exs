defmodule Cara.Education.SessionTest do
  use ExUnit.Case, async: true

  import Mox

  alias Cara.Education.Session
  alias ReqLLM.Context

  setup :verify_on_exit!

  describe "restore/4" do
    setup do
      stub(Cara.AI.ChatMock, :new_context, fn _system_prompt -> Context.new([]) end)
      stub(Cara.AI.ChatMock, :reset_context, fn _ctx -> Context.new([]) end)
      :ok
    end

    test "creates a session with restored messages" do
      student_info = %{name: "Alice", subject: "Math", age: "12", chat_id: "chat-1"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-1",
          message_id: "m1",
          role: "user",
          content: "Hello",
          metadata: %{},
          branch_id: "main"
        },
        %Cara.Audit.Message{
          chat_id: "chat-1",
          message_id: "m2",
          role: "assistant",
          content: "Hi there!",
          metadata: %{},
          branch_id: "main"
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert session.student_info == student_info
      assert length(session.branched_chat.branches["main"].messages) == 2

      [m1, m2] = session.branched_chat.branches["main"].messages
      assert m1.role == :user
      assert m1.content == "Hello"
      assert m1.id == "m1"
      assert m2.role == :assistant
      assert m2.content == "Hi there!"
      assert m2.id == "m2"
    end

    test "rebuilds the LLM context from restored messages" do
      student_info = %{name: "Bob", subject: "Science", age: "14", chat_id: "chat-2"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-2",
          message_id: "m1",
          role: "user",
          content: "What is H2O?",
          metadata: %{},
          branch_id: "main"
        },
        %Cara.Audit.Message{
          chat_id: "chat-2",
          message_id: "m2",
          role: "assistant",
          content: "Water",
          metadata: %{},
          branch_id: "main"
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      context = session.branched_chat.branches["main"].context
      assert %Context{} = context
    end

    test "handles empty messages list" do
      student_info = %{name: "Carol", subject: "History", age: "13", chat_id: "chat-3"}

      session = Session.restore(student_info, Cara.AI.ChatMock, [])

      assert session.branched_chat.branches["main"].messages == []
    end

    test "sets bubble_width from ui_config" do
      student_info = %{name: "Dave", subject: "Art", age: "11", chat_id: "chat-4"}

      session = Session.restore(student_info, Cara.AI.ChatMock, [], %{bubble_width: "60%"})

      assert session.bubble_width == "60%"
    end

    test "initializes tool_usage_counts to zero" do
      student_info = %{name: "Eve", subject: "Music", age: "15", chat_id: "chat-5"}

      session = Session.restore(student_info, Cara.AI.ChatMock, [])

      refute session.tool_usage_counts == %{}
      assert Enum.all?(session.tool_usage_counts, fn {_tool, count} -> count == 0 end)
    end

    test "converts string roles to atoms" do
      student_info = %{name: "Frank", subject: "CS", age: "16", chat_id: "chat-6"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-6",
          message_id: "m1",
          role: "user",
          content: "Hi",
          metadata: %{},
          branch_id: "main"
        },
        %Cara.Audit.Message{
          chat_id: "chat-6",
          message_id: "m2",
          role: "assistant",
          content: "Hello",
          metadata: %{},
          branch_id: "main"
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert Enum.all?(session.branched_chat.branches["main"].messages, fn m ->
               m.role in [:user, :assistant]
             end)
    end
  end
end
