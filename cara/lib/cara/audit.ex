# credo:disable-for-this-file Credo.Check.Extra.UnpinnedQueryBindings
defmodule Cara.Audit do
  @moduledoc """
  Context module for auditing student chat sessions and messages.
  Provides functions to create sessions, list branches (unique chat_id + branch_id pairs),
  and retrieve messages for a specific branch.
  """

  alias Cara.Audit.Message
  alias Cara.Audit.PendingWrites
  alias Cara.Audit.Session
  alias Cara.Repo

  import Ecto.Query

  @per_page 50

  # Upper bound on how long a delete waits for a pending insert for the same
  # chat to land. The common path has nothing pending and returns immediately.
  @delete_await_timeout 1_000

  @doc """
  Ensures an audit session row exists for a chat, healing stale cookies after
  a database prune.

  The student session cookie is created by `CaraWeb.StudentController`, which
  also writes the `audit_sessions` row. If the database is pruned or reset
  between visits, the row disappears while the cookie persists. Recreating it
  here keeps the teacher dashboard / logs view coherent for the regenerated
  chat. If a row already exists, it is returned untouched.
  """
  @spec ensure_session(String.t(), map()) :: {:ok, Session.t()} | {:error, Ecto.Changeset.t()}
  def ensure_session(chat_id, student_info) do
    case get_session(chat_id) do
      %Session{} = session ->
        {:ok, session}

      nil ->
        create_or_fetch_session(chat_id, student_info)
    end
  end

  defp create_or_fetch_session(chat_id, student_info) do
    case create_session(session_attrs_from_student_info(chat_id, student_info)) do
      {:ok, session} ->
        {:ok, session}

      {:error, changeset} ->
        # Another mount may have created the row concurrently.
        existing_or_error(chat_id, changeset)
    end
  end

  defp existing_or_error(chat_id, changeset) do
    case get_session(chat_id) do
      %Session{} = session -> {:ok, session}
      nil -> {:error, changeset}
    end
  end

  defp session_attrs_from_student_info(chat_id, student_info) do
    %{
      chat_id: chat_id,
      student_name: Map.get(student_info, :name),
      student_age: parse_age(Map.get(student_info, :age)),
      student_subject: Map.get(student_info, :subject)
    }
  end

  defp parse_age(age) when is_integer(age), do: age

  defp parse_age(age) when is_binary(age) do
    case Integer.parse(age) do
      {parsed, ""} -> parsed
      _ -> nil
    end
  end

  defp parse_age(_), do: nil

  @doc """
  Inserts a message row through the configured audit insert strategy.

  The default strategy is intentionally fire-and-forget and always returns
  `:ok`: the insert is spawned on `Cara.TaskSupervisor` and the task pid is
  handed to `Cara.Audit.PendingWrites` so returning sessions can await it.
  Tests and other callers can override the strategy via the
  `:audit_insert_fn` application env, in which case its return value is
  passed through.
  """
  @spec insert_message(map()) :: :ok | {:ok, Message.t()} | {:error, Ecto.Changeset.t()}
  def insert_message(attrs) do
    insert_fn = Application.get_env(:cara, :audit_insert_fn, &default_insert/1)
    insert_fn.(attrs)
  end

  @doc false
  @spec default_insert(map()) :: :ok
  def default_insert(attrs) do
    case Task.Supervisor.start_child(Cara.TaskSupervisor, fn ->
           %Message{}
           |> Message.changeset(attrs)
           |> Repo.insert()
         end) do
      {:ok, pid} ->
        track_pending_write(attrs, pid)

      _ ->
        :ok
    end
  end

  defp track_pending_write(attrs, pid) do
    if is_binary(attrs[:chat_id]) do
      PendingWrites.track(attrs[:chat_id], pid)
    else
      :ok
    end
  end

  @doc """
  Awaits any in-flight fire-and-forget audit inserts for a chat.

  Used before restoring a session from persisted messages so a message sent
  just before navigating away is not missed on remount.
  """
  @spec await_pending_writes(String.t(), pos_integer()) :: :ok
  def await_pending_writes(chat_id, timeout \\ 5000) do
    PendingWrites.await(chat_id, timeout)
  end

  @doc """
  Creates an audit session for a student chat.
  """
  @spec create_session(map()) :: {:ok, Session.t()} | {:error, Ecto.Changeset.t()}
  def create_session(attrs) do
    %Session{}
    |> Session.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Gets a session by chat_id.
  """
  @spec get_session(String.t()) :: Session.t() | nil
  def get_session(chat_id) do
    Repo.get_by(Session, chat_id: chat_id)
  end

  @doc """
  Lists unique (chat_id, branch_id) pairs with student info, message count,
  and a content preview from the first user message.

  ## Options

  * `:search` — filters by student name or message content (case-insensitive)
  * `:page` — page number (1-based, default 1)
  * `:sort_by` — field to sort by (:date, :student, :subject, :messages)
  * `:sort_dir` — sort direction (:asc or :desc)

  Returns `{branches, total_count}` where each branch is a map with keys
  `:chat_id`, `:branch_id`, `:student_name`, `:student_age`, `:student_subject`,
  `:message_count`, `:first_user_content`, and `:last_active`.
  """
  @spec list_branches(keyword()) :: {list(map()), integer()}
  def list_branches(opts \\ []) do
    search = Keyword.get(opts, :search)
    page = Keyword.get(opts, :page, 1)
    sort_by = Keyword.get(opts, :sort_by, :date)
    sort_dir = Keyword.get(opts, :sort_dir, :desc)
    offset = (max(page, 1) - 1) * @per_page

    base_query =
      from m in Message,
        group_by: [m.chat_id, m.branch_id],
        select: %{
          chat_id: m.chat_id,
          branch_id: m.branch_id,
          message_count: count(m.id),
          first_user_content:
            fragment(
              "COALESCE((SELECT m2.content FROM audit_messages m2 WHERE m2.chat_id = ? AND m2.branch_id = ? AND m2.role = 'user' ORDER BY m2.inserted_at ASC LIMIT 1), '')",
              m.chat_id,
              m.branch_id
            ),
          last_active: max(m.inserted_at)
        }

    filtered_query =
      if search do
        term = "%#{search}%"

        from m in base_query,
          having:
            m.chat_id in subquery(from s in Session, where: ilike(s.student_name, ^term), select: s.chat_id) or
              m.chat_id in subquery(
                from msg in Message,
                  where: ilike(msg.content, ^term),
                  select: msg.chat_id,
                  distinct: true
              )
      else
        base_query
      end

    total = Repo.one(from(q in subquery(filtered_query), select: count(q.chat_id)))

    order_expr = build_order_expr(sort_by, sort_dir)

    branches_query =
      from b in subquery(filtered_query),
        left_join: s in Session,
        on: b.chat_id == s.chat_id,
        select: %{
          chat_id: b.chat_id,
          branch_id: b.branch_id,
          student_name: s.student_name,
          student_age: s.student_age,
          student_subject: s.student_subject,
          message_count: b.message_count,
          first_user_content: b.first_user_content,
          last_active: b.last_active
        },
        order_by: ^order_expr,
        limit: ^@per_page,
        offset: ^offset

    branches = Repo.all(branches_query)

    {branches, total}
  end

  defp build_order_expr(:date, dir), do: [{dir, dynamic([b, s], b.last_active)}]
  defp build_order_expr(:student, dir), do: [{dir, dynamic([b, s], s.student_name)}]
  defp build_order_expr(:subject, dir), do: [{dir, dynamic([b, s], s.student_subject)}]
  defp build_order_expr(:messages, dir), do: [{dir, dynamic([b, s], b.message_count)}]
  defp build_order_expr(_, dir), do: [{dir, dynamic([b, s], b.last_active)}]

  @doc """
  Lists all audit messages for a specific chat branch, ordered by inserted_at.
  """
  @spec list_messages_for_branch(String.t(), String.t()) :: [Message.t()]
  def list_messages_for_branch(chat_id, branch_id) do
    query =
      from m in Message,
        where: m.chat_id == ^chat_id and m.branch_id == ^branch_id,
        order_by: [asc: m.inserted_at, asc: m.id]

    Repo.all(query)
  end

  @doc """
  Lists all audit messages for a chat, ordered by inserted_at.
  Useful for restoring a session from persisted messages.
  """
  @spec list_messages_for_chat(String.t()) :: [Message.t()]
  def list_messages_for_chat(chat_id) do
    query =
      from m in Message,
        where: m.chat_id == ^chat_id,
        order_by: [asc: m.inserted_at, asc: m.id]

    Repo.all(query)
  end

  @doc """
  Marks a persisted audit message as deleted by setting `metadata["deleted"] = true`.

  Deleted messages remain in the logs but are excluded from restored sessions
  in the student chat.
  """
  @spec mark_message_deleted(String.t(), String.t()) ::
          {:ok, Message.t()} | {:error, term()}
  def mark_message_deleted(chat_id, message_id) do
    # The initial insert is fire-and-forget; wait briefly for it to land so
    # the delete update cannot race ahead of it (which would silently no-op).
    await_pending_writes(chat_id, @delete_await_timeout)

    case Repo.get_by(Message, chat_id: chat_id, message_id: message_id) do
      nil ->
        {:error, :not_found}

      message ->
        metadata = Map.put(message.metadata || %{}, "deleted", true)

        message
        |> Message.changeset(%{metadata: metadata})
        |> Repo.update()
    end
  end
end
