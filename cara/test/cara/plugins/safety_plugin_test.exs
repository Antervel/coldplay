defmodule Cara.Plugins.SafetyPluginTest do
  use ExUnit.Case, async: false

  alias Cara.Education.MessagePipeline.Context
  alias Cara.Plugins.SafetyPlugin

  setup do
    original_disabled = Application.get_env(:cara, :disable_guard_globally)
    original_settings = Application.get_env(:cara, :content_classifier_settings)
    original_monitoring = Application.get_env(:cara, :enable_teacher_monitoring)

    on_exit(fn ->
      Application.put_env(:cara, :disable_guard_globally, original_disabled)
      Application.put_env(:cara, :content_classifier_settings, original_settings)
      Application.put_env(:cara, :enable_teacher_monitoring, original_monitoring)
    end)

    :ok
  end

  test "classify/3 skips classification when classifier settings and monitoring are disabled" do
    Application.put_env(:cara, :disable_guard_globally, false)
    Application.put_env(:cara, :content_classifier_settings, enabled: false)
    Application.put_env(:cara, :enable_teacher_monitoring, false)

    assert SafetyPlugin.classify("hello", :student, nil) == %{
             status: :safe,
             score: 0.0,
             should_classify: false
           }
  end

  test "on_message/2 classifies when no precomputed classification is present" do
    Application.put_env(:cara, :disable_guard_globally, true)

    context = %Context{content: "hello", role: :student, event: :on_message}

    updated = SafetyPlugin.on_message(context, [])

    assert updated.status == :ok
    assert updated.metadata.safety_score == 0.0
  end

  test "on_message/2 blocks when precomputed classification is unsafe" do
    context = %Context{
      content: "bad",
      role: :student,
      event: :on_message,
      assigns: %{
        safety_classification: %{status: :unsafe, score: 0.9, should_classify: true}
      }
    }

    updated = SafetyPlugin.on_message(context, [])

    assert updated.status == :blocked
    assert updated.metadata.safety_score == 0.9
  end

  test "on_message/2 does not block unsafe scores when classification is disabled for the role" do
    context = %Context{
      content: "bad",
      role: :student,
      event: :on_message,
      assigns: %{
        safety_classification: %{status: :unsafe, score: 0.9, should_classify: false}
      }
    }

    updated = SafetyPlugin.on_message(context, [])

    assert updated.status == :ok
    assert updated.metadata.safety_score == 0.9
  end
end
