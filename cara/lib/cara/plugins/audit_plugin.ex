defmodule Cara.Plugins.AuditPlugin do
  @moduledoc """
  A pipeline plugin that persists completed messages to Postgres for auditing.

  Only listens to `:on_message` events (not `:on_chunk`) to avoid
  overwhelming the database with chunk-level inserts.

  Inserts go through `Cara.Audit.insert_message/1`. Its default strategy is
  fire-and-forget: the insert runs under `Cara.TaskSupervisor` and the task
  pid is registered with `Cara.Audit.PendingWrites` so returning sessions can
  await in-flight writes. Tests can override the strategy through the
  `:audit_insert_fn` application env.
  """

  use Cara.Education.PipelinePlugin

  alias Cara.Audit

  @impl true
  def on_message(context, _opts) do
    message_obj = context.assigns[:message_obj]

    if message_obj && context.chat_id do
      branched_chat = context.branched_chat
      current_branch = Map.get(branched_chat.branches || %{}, branched_chat.current_branch_id) || %{}

      attrs = %{
        chat_id: context.chat_id,
        message_id: message_obj.id,
        role: to_string(message_obj.role),
        content: message_obj.content,
        metadata: Map.merge(context.metadata, message_obj.metadata),
        branch_id: branched_chat.current_branch_id,
        parent_branch_id: Map.get(current_branch, :parent_branch_id),
        parent_message_id: Map.get(current_branch, :parent_message_id)
      }

      Audit.insert_message(attrs)
    end

    context
  end
end
