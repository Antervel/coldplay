defmodule CaraWeb.TeacherLive do
  use CaraWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    monitoring_enabled = Application.get_env(:cara, :enable_teacher_monitoring, true)

    if connected?(socket) do
      if monitoring_enabled do
        Phoenix.PubSub.subscribe(Cara.PubSub, "teacher:monitor")
        Phoenix.PubSub.broadcast(Cara.PubSub, "teacher:monitor", {:teacher_joined, nil})
      end
    end

    {:ok,
     socket
     |> assign(:page_title, "Teacher Dashboard")
     |> assign(:monitoring_enabled, monitoring_enabled)
     |> assign(:chat_count, 0)
     |> assign(:chat_data, %{})
     |> stream(:chats, [], reset: true)}
  end

  @impl true
  def handle_info({:chat_started, %{id: id, student: student}}, socket) do
    chat =
      case Map.get(socket.assigns.chat_data, id) do
        nil -> %{id: id, student: student, messages: [], max_score: 0.0}
        existing -> %{existing | student: student}
      end

    new_count =
      if Map.has_key?(socket.assigns.chat_data, id) do
        socket.assigns.chat_count
      else
        socket.assigns.chat_count + 1
      end

    {:noreply,
     socket
     |> assign(:chat_data, Map.put(socket.assigns.chat_data, id, chat))
     |> stream_insert(:chats, chat, at: -1)
     |> assign(:chat_count, new_count)}
  end

  @impl true
  def handle_info({:chat_left, %{id: id}}, socket) do
    chat = %{id: id}

    {:noreply,
     socket
     |> assign(:chat_data, Map.delete(socket.assigns.chat_data, id))
     |> stream_delete(:chats, chat)
     |> assign(:chat_count, max(0, socket.assigns.chat_count - 1))}
  end

  @impl true
  def handle_info({:chat_state, %{id: id, student: student, messages: messages}}, socket) do
    messages = Enum.map(messages, &normalize_message/1)

    new_chat = %{
      id: id,
      student: student,
      messages: messages,
      max_score: calculate_max_score(messages)
    }

    new_count =
      if Map.has_key?(socket.assigns.chat_data, id) do
        socket.assigns.chat_count
      else
        socket.assigns.chat_count + 1
      end

    {:noreply,
     socket
     |> assign(:chat_data, Map.put(socket.assigns.chat_data, id, new_chat))
     |> stream_insert(:chats, new_chat)
     |> assign(:chat_count, new_count)}
  end

  @impl true
  def handle_info({:new_message, %{chat_id: chat_id, message: message}}, socket) do
    case Map.get(socket.assigns.chat_data, chat_id) do
      nil ->
        {:noreply, socket}

      chat ->
        new_messages = chat.messages ++ [normalize_message(message)]
        new_score = get_message_score(message)
        max_score = max(chat.max_score, new_score)

        updated_chat = %{chat | messages: new_messages, max_score: max_score}

        {:noreply,
         socket
         |> assign(:chat_data, Map.put(socket.assigns.chat_data, chat_id, updated_chat))
         |> stream_insert(:chats, updated_chat)}
    end
  end

  @impl true
  def handle_info({:message_deleted, %{chat_id: chat_id, message_id: message_id}}, socket) do
    case Map.get(socket.assigns.chat_data, chat_id) do
      nil ->
        {:noreply, socket}

      chat ->
        updated_chat = %{chat | messages: mark_deleted(chat.messages, message_id)}

        {:noreply,
         socket
         |> assign(:chat_data, Map.put(socket.assigns.chat_data, chat_id, updated_chat))
         |> stream_insert(:chats, updated_chat)}
    end
  end

  # Ignore other messages (like broadcasted from self)
  @impl true
  def handle_info({:teacher_joined, _}, socket), do: {:noreply, socket}

  defp calculate_max_score(messages) do
    messages
    |> Enum.map(&get_message_score/1)
    |> case do
      [] -> 0.0
      scores -> Enum.max(scores)
    end
  end

  defp get_message_score(message) do
    message |> Map.get(:metadata, %{}) |> Map.get(:safety_score, 0.0)
  end

  defp border_class(chat) do
    score = Map.get(chat, :max_score, 0.0)

    cond do
      score >= 0.7 -> "border-red-500"
      score >= 0.3 -> "border-yellow-400"
      true -> "border-green-500"
    end
  end

  defp mark_deleted(messages, message_id) do
    Enum.map(messages, fn msg ->
      if msg.id == message_id do
        Map.put(msg, :deleted, true)
      else
        msg
      end
    end)
  end

  defp normalize_message(message) do
    metadata = Map.get(message, :metadata, %{})

    deleted =
      Map.get(message, :deleted, false) ||
        Map.get(metadata, :deleted, false) ||
        Map.get(metadata, "deleted", false)

    Map.put(message, :deleted, deleted)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="min-h-screen bg-gray-100 p-8">
      <h1 class="text-3xl font-bold mb-8 text-gray-800">Teacher Dashboard</h1>

      <%= if @monitoring_enabled do %>
        <div id="chats" phx-update="stream" class="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6">
          <%= for {id, chat} <- @streams.chats do %>
            <div
              id={id}
              class={"bg-white rounded-lg shadow-md flex flex-col h-[500px] overflow-hidden border-4 #{border_class(chat)}"}
            >
              <div class="bg-blue-600 text-white p-4">
                <h2 class="font-bold text-lg">{chat.student.name}</h2>
                <p class="text-sm opacity-80">{chat.student.subject} • {chat.student.age} years old</p>
              </div>

              <div class="flex-1 overflow-y-auto p-4 space-y-4 bg-gray-50">
                <%= for message <- chat.messages do %>
                  <div class={"flex flex-col #{if message.sender == :user, do: "items-end", else: "items-start"}"}>
                    <div class={"max-w-[85%] rounded-lg p-3 text-sm #{message_class(message)}"}>
                      <%= if Map.get(message, :deleted, false) do %>
                        <div class="text-xs font-bold uppercase mb-1 opacity-70">Deleted by student</div>
                        <div class="line-through opacity-60">
                          {render_markdown(message.content, "teacher-#{chat.id}-#{message.id}", sanitize: true)}
                        </div>
                      <% else %>
                        {render_markdown(message.content, "teacher-#{chat.id}-#{message.id}", sanitize: true)}
                      <% end %>
                    </div>
                  </div>
                <% end %>
              </div>
            </div>
          <% end %>
          <%= if @chat_count == 0 do %>
            <div id="chats-empty" class="col-span-full text-center py-20 text-gray-500">
              <p class="text-xl">No active students.</p>
              <p class="text-sm">Waiting for students to join...</p>
            </div>
          <% end %>
        </div>
      <% else %>
        <div class="text-center py-20 text-gray-500 bg-white rounded-lg shadow-md">
          <p class="text-xl font-bold text-red-600">Monitoring is disabled.</p>
          <p class="text-sm mt-2">
            Please enable <code>:enable_teacher_monitoring</code> in your configuration to use this dashboard.
          </p>
        </div>
      <% end %>
    </div>
    """
  end

  defp message_class(message) do
    base =
      if message.sender == :user,
        do: "bg-yellow-100 text-gray-800",
        else: "bg-white border border-gray-200 text-gray-800"

    if Map.get(message, :deleted, false) do
      "bg-red-50 border border-red-200 text-red-800"
    else
      base
    end
  end
end
