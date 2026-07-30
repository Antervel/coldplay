defmodule CaraWeb.ChatLivePersistenceTest do
  use CaraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mox

  alias Cara.Repo
  alias ReqLLM.Context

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

  defp insert_session(chat_id, name, age, subject) do
    Repo.insert!(%Cara.Audit.Session{
      chat_id: chat_id,
      student_name: name,
      student_age: age,
      student_subject: subject
    })
  end

  defp insert_message(chat_id, message_id, role, content) do
    Repo.insert!(%Cara.Audit.Message{
      chat_id: chat_id,
      message_id: message_id,
      role: role,
      content: content,
      metadata: %{},
      branch_id: "main"
    })
  end
end
