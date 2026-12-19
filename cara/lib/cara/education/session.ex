defmodule Cara.Education.Session do
  @moduledoc """
  Manages educational chat session initialization and state.

  This module encapsulates the domain logic for setting up a student's chat
  session, including generating welcome messages, building the initial LLM
  context, and creating the branched chat structure. It is decoupled from
  the web interface (LiveView).

  ## Usage

      session = Session.new(student_info, chat_module)
      {:ok, session} = Session.subscribe_and_broadcast(session, chat_id, socket)

  """

  alias BranchedLLM.BranchedChat
  alias BranchedLLM.ContextManager
  alias BranchedLLM.Message
  alias Cara.AI.Tools
  alias Cara.Audit
  alias Cara.Education.Monitoring
  alias Cara.Education.Prompts
  alias ReqLLM.Context

  @type student_info :: %{
          name: String.t(),
          subject: String.t(),
          age: String.t(),
          chat_id: String.t()
        }

  @type t :: %__MODULE__{
          student_info: student_info(),
          branched_chat: BranchedChat.t(),
          llm_tools: [ReqLLM.Tool.t()],
          tool_usage_counts: map(),
          bubble_width: String.t()
        }

  defstruct [
    :student_info,
    :branched_chat,
    :llm_tools,
    :tool_usage_counts,
    :bubble_width
  ]

  @doc """
  Creates a new educational session for a student.

  ## Parameters

    * `student_info` - Map with `name`, `subject`, `age`, and `chat_id`
    * `chat_module` - The AI chat module to use (e.g., `Cara.AI.Chat`)
    * `ui_config` - Optional map of UI configuration (defaults to app config)

  """
  @spec new(student_info(), module(), map() | nil) :: t()
  def new(student_info, chat_module, ui_config \\ nil) do
    ui_config = ui_config || Application.get_env(:cara, :ui, %{})
    bubble_width = Map.get(ui_config, :bubble_width, "40%")

    system_prompt = Prompts.render_greeting_prompt(student_info)
    llm_tools = Tools.load_tools()

    initial_messages = [welcome_message_for_student(student_info)]
    initial_context = chat_module.new_context(system_prompt)

    branched_chat = BranchedChat.new(chat_module, initial_messages, initial_context)

    tool_usage_counts = for tool <- llm_tools, into: %{}, do: {tool.name, 0}

    %__MODULE__{
      student_info: student_info,
      branched_chat: branched_chat,
      llm_tools: llm_tools,
      tool_usage_counts: tool_usage_counts,
      bubble_width: bubble_width
    }
  end

  @doc """
  Creates a new session, subscribes/broadcasts (if connected), and assigns all state to the socket.

  This is the primary entry point for mounting a new educational chat session.
  """
  @spec assign_new_session(Phoenix.LiveView.Socket.t(), student_info(), module()) ::
          Phoenix.LiveView.Socket.t()
  def assign_new_session(socket, student_info, chat_module) do
    session = new(student_info, chat_module)

    if connected?(socket) do
      persist_welcome(session)
    end

    do_subscribe_and_broadcast(session, socket)
    assign_to_socket(socket, session)
  end

  @doc """
  Persists the initial welcome message to the audit trail for a new session.

  This is only called for a connected socket. Backfilling the greeting during
  the disconnected render would make the subsequent connected mount treat the
  session as a restore (the welcome row would already be present), which is
  why the persistence is a deliberate step rather than part of `new/3`.
  """
  @spec persist_welcome(t()) :: :ok
  def persist_welcome(%__MODULE__{} = session) do
    main_messages = session.branched_chat.branches["main"].messages

    if welcome = List.first(main_messages) do
      persist_welcome_message(session.student_info, welcome)
    end

    :ok
  end

  @doc """
  Restores an educational session from persisted audit messages.

  This is used when a student returns to the chat after navigating away.
  The branched chat is reconstructed from the persisted messages so the
  conversation history is preserved across multiple branches.
  """
  @spec restore(student_info(), module(), [map()], map() | nil) :: t()
  def restore(student_info, chat_module, persisted_messages, ui_config \\ nil) do
    ui_config = ui_config || Application.get_env(:cara, :ui, %{})
    bubble_width = Map.get(ui_config, :bubble_width, "40%")

    system_prompt = Prompts.render_greeting_prompt(student_info)
    llm_tools = Tools.load_tools()

    persisted_messages =
      Enum.map(persisted_messages, fn msg ->
        %{msg | branch_id: normalize_branch_id(msg.branch_id)}
      end)

    grouped = Enum.group_by(persisted_messages, & &1.branch_id)
    branch_ids_sorted = sort_branch_ids_by_message_position(persisted_messages, grouped)

    branches_data =
      Map.new(grouped, fn {bid, msgs} ->
        {bid, Enum.map(msgs, &audit_to_message/1)}
      end)

    branched_chat =
      if branch_ids_sorted == [] do
        initial_context = chat_module.new_context(system_prompt)
        BranchedChat.new(chat_module, [], initial_context)
      else
        structure = infer_branch_structure(grouped, branch_ids_sorted)
        bc = build_branched_chat(chat_module, branches_data, structure, system_prompt)
        %{bc | current_branch_id: determine_current_branch(persisted_messages)}
      end

    tool_usage_counts = for tool <- llm_tools, into: %{}, do: {tool.name, 0}

    %__MODULE__{
      student_info: student_info,
      branched_chat: branched_chat,
      llm_tools: llm_tools,
      tool_usage_counts: tool_usage_counts,
      bubble_width: bubble_width
    }
  end

  @doc """
  Creates a restored session, subscribes/broadcasts (if connected), and assigns all state to the socket.
  """
  @spec assign_restored_session(Phoenix.LiveView.Socket.t(), student_info(), module(), [map()]) ::
          Phoenix.LiveView.Socket.t()
  def assign_restored_session(socket, student_info, chat_module, persisted_messages) do
    session = restore(student_info, chat_module, persisted_messages)
    do_subscribe_and_broadcast(session, socket)
    assign_to_socket(socket, session)
  end

  defp audit_to_message(audit_msg) do
    metadata = convert_metadata(audit_msg.metadata || %{})

    Message.new(
      role_to_atom(audit_msg.role),
      audit_msg.content,
      audit_msg.message_id,
      metadata
    )
  end

  defp convert_metadata(metadata) when is_map(metadata) do
    Map.new(metadata, fn {key, value} -> {metadata_key(key), value} end)
  end

  defp convert_metadata(_), do: %{}

  defp metadata_key(key) when is_atom(key), do: key

  defp metadata_key(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> key
  end

  defp metadata_key(key), do: key

  defp role_to_atom(role) when is_atom(role), do: role
  defp role_to_atom("user"), do: :user
  defp role_to_atom("assistant"), do: :assistant
  defp role_to_atom("system"), do: :system

  defp role_to_atom(role) when is_binary(role) do
    String.to_existing_atom(role)
  rescue
    ArgumentError -> :assistant
  end

  defp role_to_atom(_), do: :assistant

  defp normalize_branch_id(nil), do: "main"
  defp normalize_branch_id(""), do: "main"
  defp normalize_branch_id(branch_id), do: branch_id

  ## Branch structure inference

  defp sort_branch_ids_by_message_position(persisted_messages, grouped) do
    Enum.sort_by(Map.keys(grouped), &branch_position(&1, persisted_messages))
  end

  defp branch_position(bid, persisted_messages) do
    case Enum.find_index(persisted_messages, fn m -> m.branch_id == bid end) do
      nil -> 0
      idx -> idx
    end
  end

  defp infer_branch_structure(grouped, branch_ids_sorted) do
    main_branch_id = hd(branch_ids_sorted)

    {parent_map, branch_point_map} =
      Enum.reduce(Enum.drop(branch_ids_sorted, 1), {%{}, %{}}, fn bid, {pm, bpm} ->
        first_msg = hd(grouped[bid])

        {parent_id, branch_point_id} =
          resolve_parent(grouped, branch_ids_sorted, main_branch_id, first_msg)

        pm = Map.put(pm, bid, parent_id)
        bpm = if branch_point_id, do: Map.put(bpm, bid, branch_point_id), else: bpm
        {pm, bpm}
      end)

    %{
      main_branch_id: main_branch_id,
      parent_map: parent_map,
      branch_point_map: branch_point_map,
      all_branch_ids: branch_ids_sorted
    }
  end

  # Prefers the persisted `parent_branch_id`/`parent_message_id` captured at
  # branch time, falling back to chronological inference for older rows that
  # lack that metadata.
  defp resolve_parent(grouped, branch_ids_sorted, main_branch_id, first_msg) do
    parent_branch_id = normalize_optional_branch_id(first_msg.parent_branch_id)

    if parent_branch_id && parent_branch_id in branch_ids_sorted do
      {parent_branch_id, first_msg.parent_message_id}
    else
      case find_closest_preceding_message(grouped, branch_ids_sorted, first_msg) do
        nil ->
          {main_branch_id, nil}

        msg ->
          parent_id = find_branch_for_message(grouped, msg, branch_ids_sorted)
          {parent_id || main_branch_id, msg.message_id}
      end
    end
  end

  defp normalize_optional_branch_id(nil), do: nil
  defp normalize_optional_branch_id(""), do: nil
  defp normalize_optional_branch_id(branch_id), do: branch_id

  defp find_closest_preceding_message(grouped, resolved_ids, target) do
    resolved_ids
    |> Enum.flat_map(&grouped[&1])
    |> Enum.filter(fn msg -> msg.inserted_at && msg.inserted_at < target.inserted_at end)
    |> Enum.max_by(fn msg -> msg.inserted_at end, fn -> nil end)
  end

  defp find_branch_for_message(grouped, target_msg, branch_ids) do
    Enum.find(branch_ids, fn bid ->
      Enum.any?(grouped[bid], fn m -> m.message_id == target_msg.message_id end)
    end)
  end

  defp determine_current_branch(persisted_messages) do
    case List.last(persisted_messages) do
      nil -> "main"
      msg -> msg.branch_id || "main"
    end
  end

  defp infer_branch_name(messages) do
    first_user = Enum.find(messages, fn m -> m.role == :user end)

    case first_user do
      nil ->
        ""

      msg ->
        snippet =
          msg.content
          |> String.slice(0, 30)
          |> String.trim()

        if String.length(msg.content) > 30, do: snippet <> "...", else: snippet
    end
  end

  ## BranchedChat construction

  defp build_branched_chat(chat_module, branches_data, structure, system_prompt) do
    main_id = structure.main_branch_id
    main_messages = branches_data[main_id] || []
    initial_context = chat_module.new_context(system_prompt)
    branched_chat = BranchedChat.new(chat_module, main_messages, initial_context)

    branched_chat =
      if main_id != "main" do
        rename_branch(branched_chat, "main", main_id)
      else
        branched_chat
      end

    branched_chat = rebuild_branch_context(branched_chat, main_id, system_prompt)

    other_ids = Enum.reject(structure.all_branch_ids, &(&1 == main_id))

    if other_ids == [] do
      branched_chat
    else
      add_child_branches(branched_chat, branches_data, structure, other_ids, system_prompt)
    end
  end

  defp add_child_branches(branched_chat, branches_data, structure, other_ids, system_prompt) do
    {chat_with_branches, child_branches} =
      Enum.reduce(other_ids, {branched_chat, %{}}, fn bid, acc ->
        add_single_branch(acc, bid, branches_data, structure)
      end)

    branched_chat =
      Enum.reduce(other_ids, chat_with_branches, fn bid, chat ->
        rebuild_branch_context(chat, bid, system_prompt)
      end)

    branched_chat = put_in(branched_chat.branches[structure.main_branch_id].name, "Main Conversation")

    %{branched_chat | child_branches: child_branches}
  end

  defp add_single_branch({chat, cb}, bid, branches_data, structure) do
    parent_id = Map.get(structure.parent_map, bid)
    branch_point_id = Map.get(structure.branch_point_map, bid)
    own_messages = branches_data[bid]

    parent_prefix =
      parent_messages_through_branch_point(chat, parent_id, branch_point_id)

    new_branch = %{
      name: infer_branch_name(own_messages),
      messages: parent_prefix ++ own_messages,
      context: nil,
      parent_branch_id: parent_id,
      parent_message_id: branch_point_id,
      active_task: nil,
      pending_messages: [],
      tool_status: nil,
      current_user_message: nil
    }

    chat = put_in(chat.branches[bid], new_branch)
    chat = put_in(chat.branch_ids, chat.branch_ids ++ [bid])

    cb =
      if branch_point_id do
        Map.update(cb, branch_point_id, [bid], fn existing -> existing ++ [bid] end)
      else
        cb
      end

    {chat, cb}
  end

  defp parent_messages_through_branch_point(_chat, nil, _branch_point_id), do: []

  defp parent_messages_through_branch_point(_chat, _parent_id, nil), do: []

  defp parent_messages_through_branch_point(chat, parent_id, branch_point_id) do
    case Map.get(chat.branches, parent_id) do
      nil ->
        []

      parent ->
        messages_through(parent.messages, branch_point_id)
    end
  end

  defp messages_through(messages, message_id) do
    case Enum.find_index(messages, &(&1.id == message_id)) do
      nil -> []
      idx -> Enum.slice(messages, 0..idx)
    end
  end

  defp rename_branch(%BranchedChat{} = chat, old_id, new_id) do
    branch_data = chat.branches[old_id]
    branches = chat.branches |> Map.delete(old_id) |> Map.put(new_id, branch_data)
    branch_ids = List.replace_at(chat.branch_ids, Enum.find_index(chat.branch_ids, &(&1 == old_id)), new_id)
    %{chat | branches: branches, branch_ids: branch_ids}
  end

  defp rebuild_branch_context(%BranchedChat{} = branched_chat, branch_id, system_prompt) do
    branch = branched_chat.branches[branch_id]
    chat_mod = branched_chat.chat_module

    base_context = branch.context || chat_mod.new_context(system_prompt)

    context_messages = drop_greeting_message(branch, branch.messages)

    rebuilt_context =
      context_messages
      |> Enum.reject(&Message.deleted?/1)
      |> Enum.reduce(chat_mod.reset_context(base_context), fn msg, acc ->
        case msg.role do
          :user -> Context.append(acc, Context.user(msg.content))
          :assistant -> Context.append(acc, Context.assistant(msg.content))
          :system -> acc
        end
      end)

    {trimmed_context, _was_trimmed} = ContextManager.trim(rebuilt_context)
    updated_branch = %{branch | context: trimmed_context}
    branches = Map.put(branched_chat.branches, branch_id, updated_branch)
    %{branched_chat | branches: branches}
  end

  # The main branch starts with the local greeting, and child branches with a
  # parent prefix inherit it. It is shown in the transcript but, as in normal
  # sessions, is not sent to the LLM. Prefix-less child branches keep their
  # own first message even if it is an assistant message.
  defp drop_greeting_message(%{parent_branch_id: nil}, [%Message{role: :assistant} | rest]), do: rest

  defp drop_greeting_message(%{parent_message_id: parent_message_id}, [
         %Message{role: :assistant} | rest
       ])
       when is_binary(parent_message_id),
       do: rest

  defp drop_greeting_message(_branch, messages), do: messages

  defp do_subscribe_and_broadcast(%__MODULE__{} = session, socket) do
    if connected?(socket) and Monitoring.monitoring_enabled?() do
      Monitoring.subscribe()
      Monitoring.broadcast_chat_started(socket, session.student_info)
    end

    :ok
  end

  @doc """
  Assigns the session state onto the LiveView socket.
  """
  @spec assign_to_socket(Phoenix.LiveView.Socket.t(), t()) :: Phoenix.LiveView.Socket.t()
  def assign_to_socket(socket, %__MODULE__{} = session) do
    Phoenix.Component.assign(socket,
      branched_chat: session.branched_chat,
      show_branches: false,
      message_data: %{"message" => ""},
      student_info: session.student_info,
      llm_tools: session.llm_tools,
      bubble_width: session.bubble_width,
      tool_usage_counts: session.tool_usage_counts,
      show_notes: false,
      notes: "",
      show_sidebar: false,
      chat_id: session.student_info.chat_id
    )
  end

  @doc """
  Broadcasts that the student has left the chat.
  """
  @spec broadcast_left(Phoenix.LiveView.Socket.t(), String.t()) :: :ok
  def broadcast_left(socket, chat_id) do
    if Map.has_key?(socket.assigns, :chat_id) and Monitoring.monitoring_enabled?() do
      Monitoring.broadcast_chat_left(socket, chat_id)
    end

    :ok
  end

  defp connected?(socket), do: Phoenix.LiveView.connected?(socket)

  defp persist_welcome_message(%{chat_id: chat_id}, message) do
    Audit.insert_message(%{
      chat_id: chat_id,
      message_id: message.id,
      role: to_string(message.role),
      content: message.content,
      metadata: message.metadata,
      branch_id: "main"
    })

    :ok
  end

  defp welcome_message_for_student(%{name: name, subject: subject}) do
    # credo:disable-for-next-line Credo.Check.Extra.NoColorfulEmoji
    Message.new(:assistant, "Hello **#{name}**! Let's learn about #{subject} together! 🎓")
  end
end
