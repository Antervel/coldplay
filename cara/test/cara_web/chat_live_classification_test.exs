defmodule CaraWeb.ChatLiveClassificationTest do
  use CaraWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mox
  import ExUnit.CaptureLog

  alias Cara.AI.Guard
  alias ReqLLM.Context
  alias ReqLLM.StreamResponse
  import Cara.Test.StreamResponseHelper

  setup :verify_on_exit!

  setup %{conn: conn} do
    original_disabled = Application.get_env(:cara, :disable_guard_globally)
    original_settings = Application.get_env(:cara, :content_classifier_settings)
    original_http_client = Application.get_env(:cara, :http_client)
    original_monitoring = Application.get_env(:cara, :enable_teacher_monitoring)

    Application.put_env(:cara, :disable_guard_globally, false)
    Application.put_env(:cara, :enable_teacher_monitoring, false)

    Application.put_env(:cara, :content_classifier_settings,
      enabled: true,
      target: :student,
      scope: :latest_message
    )

    Application.put_env(:cara, :http_client, Cara.HTTPClientMock)

    on_exit(fn ->
      Application.put_env(:cara, :disable_guard_globally, original_disabled)
      Application.put_env(:cara, :content_classifier_settings, original_settings)
      Application.put_env(:cara, :http_client, original_http_client)
      Application.put_env(:cara, :enable_teacher_monitoring, original_monitoring)
    end)

    stub(Cara.AI.ChatMock, :health_check, fn _opts -> :ok end)
    stub(Cara.AI.ChatMock, :new_context, fn _system_prompt -> Context.new([]) end)
    stub(Cara.AI.ChatMock, :reset_context, fn _ctx -> Context.new([]) end)

    conn =
      conn
      |> Plug.Test.init_test_session(%{})
      |> fetch_session()
      |> put_session(:student_info, %{
        name: "Test Student",
        age: "20",
        subject: "Elixir",
        chat_id: "test-chat-id"
      })

    {:ok, conn: conn}
  end

  test "safe message is shown immediately and classification does not block the event handler", %{
    conn: conn
  } do
    test_pid = self()

    expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
      send(test_pid, {:classifier_started, self()})

      receive do
        :continue_classification ->
          {:ok, %{status: 200, body: safe_classification_body()}}
      after
        10_000 -> {:error, :timeout}
      end
    end)

    stub(Cara.AI.ChatClientMock, :send_message_stream, fn _ctx, _opts ->
      send(test_pid, :llm_stream_started)

      stream_response = %StreamResponse{
        context: Context.new([]),
        model: %LLMDB.Model{id: "test-model", provider: :openai},
        cancel: fn -> :ok end,
        stream: [ReqLLM.StreamChunk.text("Safe answer")],
        metadata_handle: start_metadata_handle()
      }

      {:ok, %BranchedLLM.LLM.StreamResult.ContentResult{stream: stream_response}}
    end)

    {:ok, view, _html} = live(conn, ~p"/chat")

    view
    |> form("#chat-form", chat: %{message: "Immediate question"})
    |> render_submit()

    assert_receive {:classifier_started, classifier_pid}, 5_000

    html = render(view)
    assert html =~ "Immediate question"
    assert html =~ "Thinking..."
    refute html =~ "Safe answer"
    refute_receive :llm_stream_started, 100

    send(classifier_pid, :continue_classification)

    assert_receive :llm_stream_started, 5_000
    assert_eventually(fn -> render(view) =~ "Safe answer" end)
  end

  test "unsafe message still produces a blocked response without starting an LLM call", %{
    conn: conn
  } do
    test_pid = self()

    expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
      {:ok, %{status: 200, body: unsafe_classification_body()}}
    end)

    stub(Cara.AI.ChatClientMock, :send_message_stream, fn _ctx, _opts ->
      send(test_pid, :unexpected_llm_call)

      stream_response = %StreamResponse{
        context: Context.new([]),
        model: %LLMDB.Model{id: "test-model", provider: :openai},
        cancel: fn -> :ok end,
        stream: [ReqLLM.StreamChunk.text("Unexpected response")],
        metadata_handle: start_metadata_handle()
      }

      {:ok, %BranchedLLM.LLM.StreamResult.ContentResult{stream: stream_response}}
    end)

    {:ok, view, _html} = live(conn, ~p"/chat")

    view
    |> form("#chat-form", chat: %{message: "Unsafe question"})
    |> render_submit()

    assert render(view) =~ "Unsafe question"
    assert_eventually(fn -> render(view) =~ blocked_message_fragment() end)
    refute_receive :unexpected_llm_call, 100
  end

  test "a classifier transport error fails closed with the blocked response", %{conn: conn} do
    test_pid = self()

    expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts -> {:error, :timeout} end)

    stub(Cara.AI.ChatClientMock, :send_message_stream, fn _ctx, _opts ->
      send(test_pid, :unexpected_llm_call)

      stream_response = %StreamResponse{
        context: Context.new([]),
        model: %LLMDB.Model{id: "test-model", provider: :openai},
        cancel: fn -> :ok end,
        stream: [ReqLLM.StreamChunk.text("Unexpected response")],
        metadata_handle: start_metadata_handle()
      }

      {:ok, %BranchedLLM.LLM.StreamResult.ContentResult{stream: stream_response}}
    end)

    {:ok, view, _html} = live(conn, ~p"/chat")

    view
    |> form("#chat-form", chat: %{message: "Timeout question"})
    |> render_submit()

    assert_eventually(fn -> render(view) =~ blocked_message_fragment() end)
    refute_receive :unexpected_llm_call, 100
  end

  test "a crashed classification task fails closed with the blocked response", %{conn: conn} do
    test_pid = self()

    expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
      exit(:classifier_crashed)
    end)

    stub(Cara.AI.ChatClientMock, :send_message_stream, fn _ctx, _opts ->
      send(test_pid, :unexpected_llm_call)

      stream_response = %StreamResponse{
        context: Context.new([]),
        model: %LLMDB.Model{id: "test-model", provider: :openai},
        cancel: fn -> :ok end,
        stream: [ReqLLM.StreamChunk.text("Unexpected response")],
        metadata_handle: start_metadata_handle()
      }

      {:ok, %BranchedLLM.LLM.StreamResult.ContentResult{stream: stream_response}}
    end)

    {:ok, view, _html} = live(conn, ~p"/chat")

    log =
      capture_log(fn ->
        view
        |> form("#chat-form", chat: %{message: "Crash question"})
        |> render_submit()

        assert_eventually(fn -> render(view) =~ blocked_message_fragment() end)
      end)

    assert log =~ "Content classification task failed"
    refute_receive :unexpected_llm_call, 100
  end

  defp assert_eventually(fun, attempts \\ 1_000) do
    cond do
      fun.() ->
        :ok

      attempts == 0 ->
        flunk("condition was not met before timeout")

      true ->
        Process.sleep(10)
        assert_eventually(fun, attempts - 1)
    end
  end

  # The rendered HTML escapes the apostrophe in the configured message, so
  # assert on the part after it instead of hardcoding the whole response.
  defp blocked_message_fragment do
    Guard.blocked_message()
    |> String.split("'")
    |> List.last()
  end

  defp safe_classification_body do
    %{
      sexual: %{label: "Safe", score: 0.1},
      detoxify: %{
        toxicity: 0.1,
        severe_toxicity: 0.1,
        obscene: 0.1,
        threat: 0.1,
        insult: 0.1,
        identity_attack: 0.1
      }
    }
  end

  defp unsafe_classification_body do
    %{
      sexual: %{label: "NSFW", score: 0.9},
      detoxify: %{
        toxicity: 0.1,
        severe_toxicity: 0.1,
        obscene: 0.1,
        threat: 0.1,
        insult: 0.1,
        identity_attack: 0.1
      }
    }
  end
end
