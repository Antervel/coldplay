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

    test "restores deleted messages with deleted flag set" do
      student_info = %{name: "Dana", subject: "Art", age: "11", chat_id: "chat-deleted"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-deleted",
          message_id: "m1",
          role: "user",
          content: "Keep me",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-deleted",
          message_id: "m2",
          role: "assistant",
          content: "Delete me",
          metadata: %{"deleted" => true},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      messages = session.branched_chat.branches["main"].messages
      assert length(messages) == 2
      refute BranchedLLM.Message.deleted?(Enum.at(messages, 0))
      assert BranchedLLM.Message.deleted?(Enum.at(messages, 1))
    end

    test "restores multiple branches with their own messages" do
      student_info = %{name: "Grace", subject: "Physics", age: "15", chat_id: "chat-7"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-7",
          message_id: "m1",
          role: "user",
          content: "What is gravity?",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-7",
          message_id: "m2",
          role: "assistant",
          content: "A force",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-7",
          message_id: "m3",
          role: "user",
          content: "Tell me about black holes",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-7",
          message_id: "m4",
          role: "assistant",
          content: "They are dense",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:03:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-7",
          message_id: "m5",
          role: "user",
          content: "What about dark matter?",
          metadata: %{},
          branch_id: "branch-dark",
          inserted_at: ~U[2024-01-01 10:04:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-7",
          message_id: "m6",
          role: "assistant",
          content: "Dark matter is mysterious",
          metadata: %{},
          branch_id: "branch-dark",
          inserted_at: ~U[2024-01-01 10:05:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert Map.has_key?(session.branched_chat.branches, "main")
      assert Map.has_key?(session.branched_chat.branches, "branch-dark")

      assert length(session.branched_chat.branches["main"].messages) == 4
      assert length(session.branched_chat.branches["branch-dark"].messages) == 6

      branch_contents =
        Enum.map(session.branched_chat.branches["branch-dark"].messages, & &1.content)

      assert branch_contents == [
               "What is gravity?",
               "A force",
               "Tell me about black holes",
               "They are dense",
               "What about dark matter?",
               "Dark matter is mysterious"
             ]
    end

    test "sets current_branch_id to the most recently active branch" do
      student_info = %{name: "Heidi", subject: "Chemistry", age: "14", chat_id: "chat-8"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-8",
          message_id: "m1",
          role: "user",
          content: "First",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-8",
          message_id: "m2",
          role: "assistant",
          content: "Reply",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-8",
          message_id: "m3",
          role: "user",
          content: "Newer branch",
          metadata: %{},
          branch_id: "branch-new",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert session.branched_chat.current_branch_id == "branch-new"
    end

    test "sets child_branches linking parent messages to child branches" do
      student_info = %{name: "Ivan", subject: "Biology", age: "13", chat_id: "chat-9"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-9",
          message_id: "m1",
          role: "user",
          content: "What is DNA?",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-9",
          message_id: "m2",
          role: "assistant",
          content: "It is a molecule",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-9",
          message_id: "m3",
          role: "user",
          content: "What about RNA?",
          metadata: %{},
          branch_id: "branch-rna",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert session.branched_chat.child_branches != %{}
    end

    test "infers branch name from the first user message" do
      student_info = %{name: "Judy", subject: "History", age: "12", chat_id: "chat-10"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-10",
          message_id: "m1",
          role: "user",
          content: "Tell me about ancient Rome",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-10",
          message_id: "m2",
          role: "assistant",
          content: "Rome was founded...",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-10",
          message_id: "m3",
          role: "user",
          content: "What about Egypt?",
          metadata: %{},
          branch_id: "branch-egypt",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert session.branched_chat.branches["main"].name == "Main Conversation"
      assert session.branched_chat.branches["branch-egypt"].name == "What about Egypt?"
    end

    test "maintains branch_ids list with all branches" do
      student_info = %{name: "Karl", subject: "Geography", age: "11", chat_id: "chat-11"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-11",
          message_id: "m1",
          role: "user",
          content: "Where is France?",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-11",
          message_id: "m2",
          role: "user",
          content: "What about Germany?",
          metadata: %{},
          branch_id: "branch-de",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-11",
          message_id: "m3",
          role: "user",
          content: "And Italy?",
          metadata: %{},
          branch_id: "branch-it",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert "main" in session.branched_chat.branch_ids
      assert "branch-de" in session.branched_chat.branch_ids
      assert "branch-it" in session.branched_chat.branch_ids
    end

    test "reconstructs branch when no branch is named main" do
      student_info = %{name: "Leo", subject: "Music", age: "10", chat_id: "chat-12"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-12",
          message_id: "m1",
          role: "user",
          content: "Play a note",
          metadata: %{},
          branch_id: "custom-branch",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-12",
          message_id: "m2",
          role: "assistant",
          content: "Here is a C",
          metadata: %{},
          branch_id: "custom-branch",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert Map.has_key?(session.branched_chat.branches, "custom-branch")
      assert session.branched_chat.current_branch_id == "custom-branch"
    end

    test "handles NaiveDateTime timestamps from database" do
      student_info = %{name: "Nina", subject: "Geology", age: "13", chat_id: "chat-14"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-14",
          message_id: "m1",
          role: "user",
          content: "Q1",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~N[2024-06-01 10:00:00]
        },
        %Cara.Audit.Message{
          chat_id: "chat-14",
          message_id: "m2",
          role: "assistant",
          content: "A1",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~N[2024-06-01 10:01:00]
        },
        %Cara.Audit.Message{
          chat_id: "chat-14",
          message_id: "m3",
          role: "user",
          content: "Q2",
          metadata: %{},
          branch_id: "branch-b",
          inserted_at: ~N[2024-06-01 10:02:00]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert Map.has_key?(session.branched_chat.branches, "main")
      assert Map.has_key?(session.branched_chat.branches, "branch-b")
      assert session.branched_chat.current_branch_id == "branch-b"
    end

    test "restores parent_branch_id on child branches" do
      student_info = %{name: "Maria", subject: "Literature", age: "15", chat_id: "chat-13"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-13",
          message_id: "m1",
          role: "user",
          content: "What is a sonnet?",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-13",
          message_id: "m2",
          role: "assistant",
          content: "14 lines",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-13",
          message_id: "m3",
          role: "user",
          content: "What about haikus?",
          metadata: %{},
          branch_id: "branch-h",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert session.branched_chat.branches["branch-h"].parent_branch_id == "main"
    end

    test "uses persisted parent metadata for branches from older messages" do
      student_info = %{name: "Olga", subject: "Math", age: "14", chat_id: "chat-15"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-15",
          message_id: "m1",
          role: "user",
          content: "First",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-15",
          message_id: "m2",
          role: "assistant",
          content: "Second",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-15",
          message_id: "m3",
          role: "assistant",
          content: "Third",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-15",
          message_id: "m4",
          role: "assistant",
          content: "Fourth",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:03:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-15",
          message_id: "m5",
          role: "user",
          content: "Branch from m2",
          metadata: %{},
          branch_id: "branch-old",
          parent_branch_id: "main",
          parent_message_id: "m2",
          inserted_at: ~U[2024-01-01 10:04:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      branch = session.branched_chat.branches["branch-old"]
      assert branch.parent_branch_id == "main"
      assert branch.parent_message_id == "m2"

      contents = Enum.map(branch.messages, & &1.content)
      assert contents == ["First", "Second", "Branch from m2"]
    end

    test "normalizes legacy messages without a branch_id into main" do
      student_info = %{name: "Nora", subject: "Math", age: "12", chat_id: "chat-legacy-nil"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-legacy-nil",
          message_id: "m1",
          role: "user",
          content: "Legacy question",
          metadata: %{},
          branch_id: nil
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      assert Map.has_key?(session.branched_chat.branches, "main")
      assert session.branched_chat.current_branch_id == "main"
      assert [%{content: "Legacy question"}] = session.branched_chat.branches["main"].messages
    end

    test "safely restores metadata and preserves unknown keys" do
      student_info = %{name: "Owen", subject: "Art", age: "11", chat_id: "chat-meta-safe"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-meta-safe",
          message_id: "m1",
          role: "user",
          content: "Hello",
          metadata: %{"deleted" => true, "unknown_dynamic_key" => "value"},
          branch_id: "main"
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      [message] = session.branched_chat.branches["main"].messages
      assert message.metadata[:deleted] == true
      assert message.metadata["unknown_dynamic_key"] == "value"
    end

    test "excludes the leading greeting from the rebuilt LLM context" do
      student_info = %{name: "Pia", subject: "Music", age: "10", chat_id: "chat-context-greeting"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-context-greeting",
          message_id: "m1",
          role: "assistant",
          content: "Hello **Pia**! Let's learn about Music together!",
          metadata: %{},
          branch_id: "main"
        },
        %Cara.Audit.Message{
          chat_id: "chat-context-greeting",
          message_id: "m2",
          role: "user",
          content: "What is a chord?",
          metadata: %{},
          branch_id: "main"
        },
        %Cara.Audit.Message{
          chat_id: "chat-context-greeting",
          message_id: "m3",
          role: "assistant",
          content: "A group of notes",
          metadata: %{},
          branch_id: "main"
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      context = session.branched_chat.branches["main"].context
      assert length(context.messages) == 2
    end

    test "keeps an assistant first message in a prefix-less child branch context" do
      student_info = %{name: "Quinn", subject: "Math", age: "12", chat_id: "chat-child-no-prefix"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-child-no-prefix",
          message_id: "m1",
          role: "user",
          content: "Main question",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-child-no-prefix",
          message_id: "m2",
          role: "assistant",
          content: "Own assistant reply",
          metadata: %{},
          branch_id: "child",
          parent_branch_id: "main",
          parent_message_id: nil,
          inserted_at: ~U[2024-01-01 10:01:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      child_context = session.branched_chat.branches["child"].context
      assert length(child_context.messages) == 1
    end

    test "falls back to heuristic when parent metadata is missing" do
      student_info = %{name: "Pablo", subject: "History", age: "13", chat_id: "chat-16"}

      messages = [
        %Cara.Audit.Message{
          chat_id: "chat-16",
          message_id: "m1",
          role: "user",
          content: "First",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:00:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-16",
          message_id: "m2",
          role: "assistant",
          content: "Second",
          metadata: %{},
          branch_id: "main",
          inserted_at: ~U[2024-01-01 10:01:00Z]
        },
        %Cara.Audit.Message{
          chat_id: "chat-16",
          message_id: "m3",
          role: "user",
          content: "Newer branch",
          metadata: %{},
          branch_id: "branch-no-parent",
          inserted_at: ~U[2024-01-01 10:02:00Z]
        }
      ]

      session = Session.restore(student_info, Cara.AI.ChatMock, messages)

      branch = session.branched_chat.branches["branch-no-parent"]
      assert branch.parent_branch_id == "main"
      assert branch.parent_message_id == "m2"
    end
  end
end
