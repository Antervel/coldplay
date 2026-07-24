defmodule Cara.AI.GuardTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  import Mox

  alias BranchedLLM.BranchedChat
  alias Cara.AI.Guard
  alias ReqLLM.Context

  setup :verify_on_exit!

  setup do
    # Save original settings
    original_settings = Application.get_env(:cara, :content_classifier_settings)
    original_disabled = Application.get_env(:cara, :disable_guard_globally)

    # Enable for these tests
    Application.put_env(:cara, :disable_guard_globally, false)

    on_exit(fn ->
      Application.put_env(:cara, :content_classifier_settings, original_settings)
      Application.put_env(:cara, :disable_guard_globally, original_disabled)
    end)

    :ok
  end

  describe "should_classify?/1" do
    test "returns false when disabled" do
      Application.put_env(:cara, :content_classifier_settings, enabled: false)
      assert Guard.should_classify?(:student) == false
      assert Guard.should_classify?(:llm) == false
    end

    test "returns true for both when enabled and target is :all" do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, target: :all)
      assert Guard.should_classify?(:student) == true
      assert Guard.should_classify?(:llm) == true
    end

    test "returns true only for student when target is :student" do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, target: :student)
      assert Guard.should_classify?(:student) == true
      assert Guard.should_classify?(:llm) == false
    end

    test "returns true only for llm when target is :llm" do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, target: :llm)
      assert Guard.should_classify?(:student) == false
      assert Guard.should_classify?(:llm) == true
    end
  end

  describe "classify/3" do
    setup do
      Application.put_env(:cara, :http_client, Cara.HTTPClientMock)
      :ok
    end

    test "returns :safe when ContentClassifier says so" do
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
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
         }}
      end)

      assert Guard.classify("hello", :student, nil) == :safe
    end

    test "returns :unsafe when ContentClassifier says so" do
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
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
         }}
      end)

      assert Guard.classify("bad stuff", :student, nil) == :unsafe
    end

    test "get_classification_and_score returns status and max score" do
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
             # score becomes 0.8
             sexual: %{label: "SFW", score: 0.2},
             detoxify: %{
               toxicity: 0.5,
               severe_toxicity: 0.1,
               obscene: 0.1,
               threat: 0.1,
               insult: 0.1,
               identity_attack: 0.1
             }
           }
         }}
      end)

      # sexual_score = 0.2, toxicity_score = 0.5. Max is 0.5.
      # thresholds are usually 0.5, so toxicity_score 0.5 is unsafe.
      assert Guard.get_classification_and_score("maybe bad", :student, nil) == {:unsafe, 0.8}
    end

    test "uses whole conversation when configured" do
      Application.put_env(:cara, :content_classifier_settings, enabled: true, scope: :whole_conversation)

      chat = BranchedChat.new(Cara.AI.Chat, [], Context.new([]))
      chat = BranchedChat.add_user_message(chat, "Hello")

      expect(Cara.HTTPClientMock, :post, 1, fn _url, opts ->
        # It should join "Hello" and "How are you?"
        assert opts[:json][:text] == "Hello\nHow are you?"

        {:ok,
         %{
           status: 200,
           body: %{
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
         }}
      end)

      assert Guard.classify("How are you?", :student, chat) == :safe
    end
  end

  describe "blocked_message/0" do
    test "returns configured message" do
      Application.put_env(:cara, :content_classifier_settings, blocked_message: "STOP!")
      assert Guard.blocked_message() == "STOP!"
    end

    test "returns default message when not configured" do
      Application.put_env(:cara, :content_classifier_settings, [])
      assert Guard.blocked_message() =~ "Sorry, I can't answer"
    end
  end

  describe "unsafe?/3" do
    setup do
      Application.put_env(:cara, :http_client, Cara.HTTPClientMock)
      Application.put_env(:cara, :disable_guard_globally, false)
      :ok
    end

    test "returns true when classify returns :unsafe" do
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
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
         }}
      end)

      assert Guard.unsafe?("bad stuff", :student, nil) == true
    end

    test "returns false when classify returns :safe" do
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:ok,
         %{
           status: 200,
           body: %{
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
         }}
      end)

      assert Guard.unsafe?("hello", :student, nil) == false
    end

    test "returns true when classify returns error" do
      expect(Cara.HTTPClientMock, :post, 1, fn _url, _opts ->
        {:error, :econnrefused}
      end)

      capture_log(fn ->
        assert Guard.unsafe?("text", :student, nil) == true
      end)
    end
  end

  describe "get_classification_and_score/3 with disable_guard_globally" do
    test "returns {:safe, 0.0} when globally disabled" do
      Application.put_env(:cara, :disable_guard_globally, true)
      assert Guard.get_classification_and_score("text", :student, nil) == {:safe, 0.0}
    end
  end

  describe "should_classify?/1 with disable_guard_globally" do
    test "returns false when disable_guard_globally is true" do
      Application.put_env(:cara, :disable_guard_globally, true)
      refute Guard.should_classify?(:student)
      refute Guard.should_classify?(:llm)
    end
  end
end
