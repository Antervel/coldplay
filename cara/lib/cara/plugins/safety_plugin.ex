defmodule Cara.Plugins.SafetyPlugin do
  @moduledoc """
  A pipeline plugin that handles safety classification using Cara.AI.Guard.

  Classification may require a synchronous HTTP request to the classifier service,
  so callers should compute it outside long-running process callbacks (for example
  with LiveView `start_async/3`) and pass the result into the pipeline context as
  `assigns.safety_classification`. The plugin then applies that precomputed result
  without performing any network calls itself.
  """

  use Cara.Education.PipelinePlugin

  alias BranchedLLM.BranchedChat
  alias Cara.AI.Guard
  alias Cara.Education.Monitoring

  @type classification :: %{
          status: :safe | :unsafe,
          score: float(),
          should_classify: boolean()
        }

  @doc """
  Computes the safety classification metadata for a message.

  This is the potentially slow part of safety handling because it can call the
  external classifier service. Run it in an async task when invoking from a
  LiveView event or info callback.
  """
  @spec classify(String.t(), atom(), BranchedChat.t() | nil) :: classification()
  def classify(content, role, branched_chat) do
    monitoring_enabled = Monitoring.monitoring_enabled?()
    should_classify = Guard.should_classify?(role)

    {status, score} =
      if should_classify or monitoring_enabled do
        Guard.get_classification_and_score(content, role, branched_chat)
      else
        {:safe, 0.0}
      end

    %{status: status, score: score, should_classify: should_classify}
  end

  @impl true
  def on_message(context, _opts) do
    classification =
      case context.assigns[:safety_classification] do
        %{status: _, score: _, should_classify: _} = classification ->
          classification

        _missing_or_malformed ->
          # Callers that did not precompute a classification still get the
          # original synchronous behaviour instead of silently bypassing safety.
          classify(context.content, context.role, context.branched_chat)
      end

    %{status: status, score: score, should_classify: should_classify} = classification
    new_status = if should_classify and status == :unsafe, do: :blocked, else: context.status

    %{context | status: new_status}
    |> update_metadata(:safety_score, score)
  end

  defp update_metadata(context, key, value) do
    %{context | metadata: Map.put(context.metadata, key, value)}
  end
end
