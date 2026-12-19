defmodule CaraWeb.ChatLivePersistenceTest do
  use CaraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mox

  alias Cara.Audit.Message
  alias Cara.Repo
  alias ReqLLM.Context
  alias ReqLLM.StreamResponse
  import Cara.Test.StreamResponseHelper

  setup :verify_on_exit!

  setup %{conn: conn} do
    stub(Cara.AI.ChatMock, :health_check, fn _opts -> :ok end)
    stub(Cara.AI.ChatMock, :new_context, fn _system_prompt -> Context.new([]) end)
    stub(Cara.AI.ChatMock, :reset_context, fn _ctx -> Context.new([]) end)

    conn = Plug.Test.init_test_session(conn, %{})
    conn = fetch_session(conn)
    {:ok, conn: conn}
  end

  describe "fresh session" do
    test "mounts with empty chat when no persisted messages exist", %{conn: conn} do
      student_info = %{name: "Fresh", age: "10", subject: "Test", chat_id: "fresh-chat"}
      conn = put_session(conn, :student_info, student_info)

      {:ok, view, html} = live(conn, ~p"/chat")

      assert has_element?(view, "form")
      refute html =~ "old message"
    end
  end

  describe "returning session" do
    test "restores a single user message", %{conn: conn} do
      chat_id = "single-msg-chat"
      student_info = %{name: "Single", age: "10", subject: "Math", chat_id: chat_id}

      insert_session(chat_id, "Single", 10, "Math")
      insert_message(chat_id, "msg-1", "user", "What is 2+2?")

      conn = put_session(conn, :student_info, student_info)
      {:ok, _view, html} = live(conn, ~p"/chat")

      assert html =~ "What is 2+2?"
    end

    test "restores a full conversation with multiple messages", %{conn: conn} do
      chat_id = "multi-msg-chat"
      student_info = %{name: "Multi", age: "12", subject: "Science", chat_id: chat_id}

      insert_session(chat_id, "Multi", 12, "Science")
      insert_message(chat_id, "m1", "user", "What is H2O?")
      insert_message(chat_id, "m2", "assistant", "Water")
      insert_message(chat_id, "m3", "user", "What about CO2?")
      insert_message(chat_id, "m4", "assistant", "Carbon dioxide")

      conn = put_session(conn, :student_info, student_info)
      {:ok, _view, html} = live(conn, ~p"/chat")

      assert html =~ "What is H2O?"
      assert html =~ "Water"
      assert html =~ "What about CO2?"
      assert html =~ "Carbon dioxide"
    end

    test "preserves message order from persisted data", %{conn: conn} do
      chat_id = "ordered-chat"
      student_info = %{name: "Order", age: "11", subject: "History", chat_id: chat_id}

      insert_session(chat_id, "Order", 11, "History")
      insert_message(chat_id, "m1", "user", "First")
      insert_message(chat_id, "m2", "user", "Second")
      insert_message(chat_id, "m3", "user", "Third")

      conn = put_session(conn, :student_info, student_info)
      {:ok, _view, html} = live(conn, ~p"/chat")

      {pos1, _} = :binary.match(html, "First")
      {pos2, _} = :binary.match(html, "Second")
      {pos3, _} = :binary.match(html, "Third")
      assert pos1 < pos2 and pos2 < pos3
    end

    test "student_info and branched_chat are set on the socket", %{conn: conn} do
      chat_id = "socket-chat"
      student_info = %{name: "Socket", age: "14", subject: "Art", chat_id: chat_id}

      insert_session(chat_id, "Socket", 14, "Art")
      insert_message(chat_id, "m1", "user", "Check assign")

      conn = put_session(conn, :student_info, student_info)
      {:ok, view, _html} = live(conn, ~p"/chat")

      state = :sys.get_state(view.pid)
      assigns = state.socket.assigns

      assert assigns.student_info == student_info
      assert assigns.branched_chat.branches["main"].messages |> length() == 1
      assert %ReqLLM.Context{} = assigns.branched_chat.branches["main"].context
    end

    test "multiple returning sessions with different chat_ids are isolated", %{conn: conn} do
      chat_id_1 = "isolated-1"
      chat_id_2 = "isolated-2"

      insert_session(chat_id_1, "Alice", 10, "Math")
      insert_message(chat_id_1, "m1", "user", "Alice message")
      insert_session(chat_id_2, "Bob", 11, "Science")
      insert_message(chat_id_2, "m2", "user", "Bob message")

      conn_1 = put_session(conn, :student_info, %{name: "Alice", age: "10", subject: "Math", chat_id: chat_id_1})
      {:ok, _view1, html1} = live(conn_1, ~p"/chat")
      assert html1 =~ "Alice message"
      refute html1 =~ "Bob message"

      conn_2 = put_session(conn, :student_info, %{name: "Bob", age: "11", subject: "Science", chat_id: chat_id_2})
      {:ok, _view2, html2} = live(conn_2, ~p"/chat")
      assert html2 =~ "Bob message"
      refute html2 =~ "Alice message"
    end
  end

  describe "multi-branch session" do
    test "does not show deleted messages after restore", %{conn: conn} do
      chat_id = "deleted-restore"
      student_info = %{name: "Dana", age: "13", subject: "Art", chat_id: chat_id}

      insert_session(chat_id, "Dana", 13, "Art")
      insert_message_at(chat_id, "m1", "user", "Keep me", "main", ~N[2024-06-01 10:00:00])
      insert_message_at(chat_id, "m2", "assistant", "Delete me", "main", ~N[2024-06-01 10:01:00], %{"deleted" => true})

      conn = put_session(conn, :student_info, student_info)
      {:ok, _view, html} = live(conn, ~p"/chat")

      assert html =~ "Keep me"
      refute html =~ "Delete me"
    end

    test "restores both branches in the branched_chat state", %{conn: conn} do
      chat_id = "branch-restore"
      student_info = %{name: "Branch", age: "13", subject: "Physics", chat_id: chat_id}

      insert_session(chat_id, "Branch", 13, "Physics")
      insert_message_at(chat_id, "m1", "user", "What is gravity?", "main", ~N[2024-06-01 10:00:00])
      insert_message_at(chat_id, "m2", "assistant", "A force", "main", ~N[2024-06-01 10:01:00])
      insert_message_at(chat_id, "m3", "user", "What about dark matter?", "branch-dark", ~N[2024-06-01 10:02:00])
      insert_message_at(chat_id, "m4", "assistant", "It is mysterious", "branch-dark", ~N[2024-06-01 10:03:00])

      conn = put_session(conn, :student_info, student_info)
      {:ok, view, _html} = live(conn, ~p"/chat")

      state = :sys.get_state(view.pid)
      branches = state.socket.assigns.branched_chat.branches

      assert Map.has_key?(branches, "main")
      assert Map.has_key?(branches, "branch-dark")
      assert length(branches["main"].messages) == 2
      assert length(branches["branch-dark"].messages) == 4
      assert branches["branch-dark"].parent_branch_id == "main"
      assert branches["branch-dark"].parent_message_id == "m2"
    end

    test "shows current branch messages in rendered HTML", %{conn: conn} do
      chat_id = "branch-render"
      student_info = %{name: "Render", age: "13", subject: "Physics", chat_id: chat_id}

      insert_session(chat_id, "Render", 13, "Physics")
      insert_message_at(chat_id, "m1", "user", "Older message", "main", ~N[2024-06-01 10:00:00])
      insert_message_at(chat_id, "m3", "user", "Newer branch message", "branch-latest", ~N[2024-06-01 10:01:00])

      conn = put_session(conn, :student_info, student_info)
      {:ok, _view, html} = live(conn, ~p"/chat")

      assert html =~ "Newer branch message"
      assert html =~ "Older message"
    end

    test "sets current_branch_id to the most recently active branch", %{conn: conn} do
      chat_id = "branch-active"
      student_info = %{name: "Active", age: "14", subject: "Chemistry", chat_id: chat_id}

      insert_session(chat_id, "Active", 14, "Chemistry")
      insert_message_at(chat_id, "m1", "user", "Main question", "main", ~N[2024-06-01 10:00:00])
      insert_message_at(chat_id, "m2", "user", "Branch question", "branch-later", ~N[2024-06-01 10:01:00])

      conn = put_session(conn, :student_info, student_info)
      {:ok, view, _html} = live(conn, ~p"/chat")

      state = :sys.get_state(view.pid)
      assert state.socket.assigns.branched_chat.current_branch_id == "branch-later"
    end

    test "maintains separate branch_ids for each branch", %{conn: conn} do
      chat_id = "branch-ids"
      student_info = %{name: "Branches", age: "12", subject: "History", chat_id: chat_id}

      insert_session(chat_id, "Branches", 12, "History")
      insert_message(chat_id, "m1", "user", "History Q", "main")
      insert_message(chat_id, "m2", "user", "Branch Q", "branch-b")

      conn = put_session(conn, :student_info, student_info)
      {:ok, view, _html} = live(conn, ~p"/chat")

      state = :sys.get_state(view.pid)
      branch_ids = state.socket.assigns.branched_chat.branch_ids
      assert "main" in branch_ids
      assert "branch-b" in branch_ids
    end

    test "restores branch from older message using persisted parent metadata", %{conn: conn} do
      chat_id = "branch-old"
      student_info = %{name: "Olga", age: "14", subject: "Math", chat_id: chat_id}

      insert_session(chat_id, "Olga", 14, "Math")
      insert_message_at(chat_id, "m1", "user", "First", "main", ~N[2024-06-01 10:00:00])
      insert_message_at(chat_id, "m2", "assistant", "Second", "main", ~N[2024-06-01 10:01:00])
      insert_message_at(chat_id, "m3", "assistant", "Third", "main", ~N[2024-06-01 10:02:00])

      insert_message_full(%{
        chat_id: chat_id,
        message_id: "m4",
        role: "user",
        content: "Branch from m2",
        branch_id: "branch-old",
        parent_branch_id: "main",
        parent_message_id: "m2",
        inserted_at: ~N[2024-06-01 10:03:00]
      })

      conn = put_session(conn, :student_info, student_info)
      {:ok, view, _html} = live(conn, ~p"/chat")

      state = :sys.get_state(view.pid)
      branch = state.socket.assigns.branched_chat.branches["branch-old"]
      assert branch.parent_branch_id == "main"
      assert branch.parent_message_id == "m2"

      contents = Enum.map(branch.messages, & &1.content)
      assert contents == ["First", "Second", "Branch from m2"]
    end
  end

  describe "session round-trip" do
    setup %{conn: conn} do
      original_fn = Application.get_env(:cara, :audit_insert_fn)
      Application.put_env(:cara, :audit_insert_fn, &sync_insert/1)

      on_exit(fn ->
        if original_fn do
          Application.put_env(:cara, :audit_insert_fn, original_fn)
        else
          Application.delete_env(:cara, :audit_insert_fn)
        end
      end)

      {:ok, conn: conn}
    end

    test "conversation persists when navigating to /settings and back", %{conn: conn} do
      chat_id = "roundtrip-chat"
      student_info = %{name: "Rita", age: "12", subject: "Science", chat_id: chat_id}

      stub(Cara.AI.ChatClientMock, :send_message_stream, fn _ctx, _opts ->
        {:ok,
         %BranchedLLM.LLM.StreamResult.ContentResult{
           stream: %StreamResponse{
             context: %ReqLLM.Context{messages: []},
             model: %LLMDB.Model{id: "test-model", provider: :openai},
             cancel: fn -> :ok end,
             stream: [ReqLLM.StreamChunk.text("Persistent answer")],
             metadata_handle: start_metadata_handle()
           }
         }}
      end)

      conn = put_session(conn, :student_info, student_info)

      {:ok, view, _html} = live(conn, ~p"/chat")

      view |> form("#chat-form", chat: %{message: "Round trip question"}) |> render_submit()
      Process.sleep(100)

      assert render(view) =~ "Round trip question"
      assert render(view) =~ "Persistent answer"

      # Navigate away to a regular controller page
      conn = get(conn, ~p"/settings")
      assert html_response(conn, 200) =~ "Settings"

      # Return to the chat and verify the conversation was restored
      {:ok, _view2, html2} = live(conn, ~p"/chat")

      assert html2 =~ "Round trip question"
      assert html2 =~ "Persistent answer"
    end

    test "welcome message is restored after navigating away", %{conn: conn} do
      chat_id = "welcome-roundtrip"
      student_info = %{name: "Willy", age: "11", subject: "Music", chat_id: chat_id}

      conn = put_session(conn, :student_info, student_info)

      {:ok, _view, html} = live(conn, ~p"/chat")
      assert html =~ "Willy"

      conn = get(conn, ~p"/settings")

      {:ok, _view2, html2} = live(conn, ~p"/chat")
      assert html2 =~ "Willy"
    end
  end

  defp insert_session(chat_id, name, age, subject) do
    Repo.insert!(%Cara.Audit.Session{
      chat_id: chat_id,
      student_name: name,
      student_age: age,
      student_subject: subject
    })
  end

  defp insert_message(chat_id, message_id, role, content, branch_id \\ "main") do
    Repo.insert!(%Cara.Audit.Message{
      chat_id: chat_id,
      message_id: message_id,
      role: role,
      content: content,
      metadata: %{},
      branch_id: branch_id
    })
  end

  defp insert_message_at(chat_id, message_id, role, content, branch_id, inserted_at) do
    Repo.insert!(%Cara.Audit.Message{
      chat_id: chat_id,
      message_id: message_id,
      role: role,
      content: content,
      metadata: %{},
      branch_id: branch_id,
      inserted_at: inserted_at
    })
  end

  defp insert_message_at(chat_id, message_id, role, content, branch_id, inserted_at, metadata) do
    Repo.insert!(%Cara.Audit.Message{
      chat_id: chat_id,
      message_id: message_id,
      role: role,
      content: content,
      metadata: metadata,
      branch_id: branch_id,
      inserted_at: inserted_at
    })
  end

  defp insert_message_full(attrs) do
    Repo.insert!(struct!(Cara.Audit.Message, Map.merge(%{metadata: %{}}, attrs)))
  end

  defp sync_insert(attrs) do
    %Message{}
    |> Message.changeset(attrs)
    |> Repo.insert()
  end
end
