defmodule Cara.Education.SessionWelcomePersistenceTest do
  use Cara.DataCase, async: false

  import Mox

  alias Cara.Audit
  alias Cara.Audit.Message
  alias Cara.Education.Session
  alias Cara.Repo
  alias ReqLLM.Context

  setup :verify_on_exit!

  setup do
    stub(Cara.AI.ChatMock, :new_context, fn _system_prompt -> Context.new([]) end)
    stub(Cara.AI.ChatMock, :reset_context, fn _ctx -> Context.new([]) end)

    original_fn = Application.get_env(:cara, :audit_insert_fn)
    Application.put_env(:cara, :audit_insert_fn, &sync_insert/1)

    on_exit(fn ->
      if original_fn do
        Application.put_env(:cara, :audit_insert_fn, original_fn)
      else
        Application.delete_env(:cara, :audit_insert_fn)
      end
    end)

    :ok
  end

  test "persists the welcome message for a new session" do
    student_info = %{name: "Wanda", subject: "Math", age: "12", chat_id: "chat-welcome"}

    session = Session.new(student_info, Cara.AI.ChatMock)
    assert Session.persist_welcome(session) == :ok

    messages = Audit.list_messages_for_chat("chat-welcome")

    assert length(messages) == 1
    assert hd(messages).role == "assistant"
    assert hd(messages).content =~ "Wanda"
    assert hd(messages).branch_id == "main"
  end

  defp sync_insert(attrs) do
    %Message{}
    |> Message.changeset(attrs)
    |> Repo.insert()
  end
end
