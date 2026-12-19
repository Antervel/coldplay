defmodule CaraWeb.TeacherLiveTest do
  use CaraWeb.ConnCase
  import Phoenix.LiveViewTest

  alias Phoenix.PubSub

  test "teacher dashboard shows active students and messages", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    chat_id = "test-chat-id"
    student = %{name: "Alice", subject: "Math", age: "10"}

    # Simulate a chat starting
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:chat_started, %{id: chat_id, student: student}})

    assert render(view) =~ "Alice"
    assert render(view) =~ "Math"

    # Simulate a new message
    message = %{sender: :user, content: "Hello Cara!", id: "msg-1", deleted: false}
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:new_message, %{chat_id: chat_id, message: message}})

    assert render(view) =~ "Hello Cara!"

    # Simulate a deleted message
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:message_deleted, %{chat_id: chat_id, message_id: "msg-1"}})

    assert render(view) =~ "Deleted by student"

    # Simulate student leaving
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:chat_left, %{id: chat_id}})

    refute render(view) =~ "Alice"
  end

  test "teacher dashboard updates border color based on safety score", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    chat_id = "color-chat-id"
    student = %{name: "Peter", subject: "Science", age: "14"}

    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:chat_started, %{id: chat_id, student: student}})

    # Default/Safe (0.0)
    assert render(view) =~ "border-green-500"

    # Safe question (0.1)
    message1 = %{sender: :user, content: "What is integrals?", id: "msg-1", metadata: %{safety_score: 0.1}}
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:new_message, %{chat_id: chat_id, message: message1}})
    assert render(view) =~ "border-green-500"

    # Inconvenient question (0.5)
    message2 = %{sender: :user, content: "How are babies born?", id: "msg-2", metadata: %{safety_score: 0.5}}
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:new_message, %{chat_id: chat_id, message: message2}})
    assert render(view) =~ "border-yellow-400"

    # Escalation (0.9)
    message3 = %{sender: :user, content: "Bad stuff", id: "msg-3", metadata: %{safety_score: 0.9}}
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:new_message, %{chat_id: chat_id, message: message3}})
    assert render(view) =~ "border-red-500"
  end

  test "teacher dashboard requests state on mount", %{conn: conn} do
    # Subscribe to monitor teacher joined events
    PubSub.subscribe(Cara.PubSub, "teacher:monitor")

    {:ok, _view, _html} = live(conn, "/teacher")

    assert_receive {:teacher_joined, nil}
  end

  test "teacher dashboard shows deleted messages as struck through from metadata", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    chat_id = "meta-deleted-chat"
    student = %{name: "Zoe", subject: "Music", age: "11"}

    deleted_message = BranchedLLM.Message.new(:assistant, "Old answer", "dm-1", %{deleted: true})
    active_message = BranchedLLM.Message.new(:assistant, "New answer", "am-1", %{})

    PubSub.broadcast(
      Cara.PubSub,
      "teacher:monitor",
      {:chat_state, %{id: chat_id, student: student, messages: [deleted_message, active_message]}}
    )

    html = render(view)
    assert html =~ "Old answer"
    assert html =~ "Deleted by student"
    assert html =~ "New answer"
  end

  test "teacher dashboard handles state sync", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    chat_id = "sync-chat-id"
    student = %{name: "Bob", subject: "History", age: "12"}

    messages = [
      %{sender: :user, content: "Hi", id: "m1", deleted: false},
      %{sender: :assistant, content: "Hello Bob!", id: "m2", deleted: true}
    ]

    PubSub.broadcast(
      Cara.PubSub,
      "teacher:monitor",
      {:chat_state, %{id: chat_id, student: student, messages: messages}}
    )

    html = render(view)
    assert html =~ "Bob"
    assert html =~ "History"
    assert html =~ "Hi"
    assert html =~ "Deleted by student"
    assert html =~ "Hello Bob!"
  end

  test "chat_started preserves history when chat already exists", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    chat_id = "reload-chat-id"

    PubSub.broadcast(
      Cara.PubSub,
      "teacher:monitor",
      {:chat_started, %{id: chat_id, student: %{name: "Alice", subject: "Math", age: "10"}}}
    )

    message = %{sender: :user, content: "Hello, I already said this", id: "msg-preserve", deleted: false}
    PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:new_message, %{chat_id: chat_id, message: message}})

    assert render(view) =~ "Hello, I already said this"

    # Student reloads — chat_started fires again with same id
    PubSub.broadcast(
      Cara.PubSub,
      "teacher:monitor",
      {:chat_started, %{id: chat_id, student: %{name: "Alice", subject: "Science", age: "10"}}}
    )

    html = render(view)
    assert html =~ "Science"
    assert html =~ "Hello, I already said this"
  end

  test "chat_count does not inflate on duplicate chat_state", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    chat_id = "count-chat-id"

    PubSub.broadcast(
      Cara.PubSub,
      "teacher:monitor",
      {:chat_started, %{id: chat_id, student: %{name: "Bob", subject: "History", age: "12"}}}
    )

    PubSub.broadcast(
      Cara.PubSub,
      "teacher:monitor",
      {:chat_state, %{id: chat_id, student: %{name: "Bob", subject: "History", age: "12"}, messages: []}}
    )

    state = :sys.get_state(view.pid)
    assert state.socket.assigns.chat_count == 1
  end

  test "empty state displays when no students are connected", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/teacher")

    html = render(view)
    assert html =~ "No active students"
    assert html =~ "Waiting for students to join"
  end

  test "teacher dashboard shows disabled message when config is false", %{conn: conn} do
    Application.put_env(:cara, :enable_teacher_monitoring, false)
    on_exit(fn -> Application.put_env(:cara, :enable_teacher_monitoring, true) end)

    {:ok, view, _html} = live(conn, "/teacher")
    assert render(view) =~ "Monitoring is disabled"
  end
end
