defmodule Pepe.CronDeliverConversationTest do
  @moduledoc """
  A scheduled task can deliver into a conversation on a channel (`conversation:<session key>`),
  so a script that wakes a customer-facing agent can have its answer land in the customer's own
  chat, with no scheduled-task header on it.
  """
  use ExUnit.Case, async: false
  use Mimic

  alias Pepe.Config
  alias Pepe.Config.Cron

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_cron_conv_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    Config.put_agent(%Pepe.Config.Agent{name: "support", system_prompt: "x", tools: []})

    Config.put_webhook("support-slack", %{
      "provider" => "slack",
      "agent" => "support",
      "mode" => "support",
      "config" => %{"bot_token" => "xoxb-1"}
    })

    :ok
  end

  test "the text goes to the conversation the session key names, on its channel" do
    parent = self()

    Mimic.stub(Req, :post, fn "https://slack.com" <> _ = url, opts ->
      send(parent, {:delivered, url, opts})
      {:ok, %{status: 200, body: %{"ok" => true}}}
    end)

    assert :ok = Pepe.Cron.deliver("conversation:slack:support:C1", "Still interested? We can help.")

    assert_receive {:delivered, "https://slack.com/api/chat.postMessage", opts}, 1000
    assert opts[:json]["channel"] == "C1"
    assert opts[:json]["text"] == "Still interested? We can help."
  end

  test "a conversation that is not on a channel is reported, not sent anywhere" do
    assert {:error, _} = Pepe.Webhooks.deliver_to_session("nonsense", "hi")
    assert {:error, _} = Pepe.Webhooks.deliver_to_session("nope:support:C1", "hi")
    assert {:error, _} = Pepe.Webhooks.deliver_to_session("slack:nobody:C1", "hi")
  end

  test "a run delivers the reply alone into the conversation, with no task header" do
    parent = self()

    Mimic.stub(Req, :post, fn "https://slack.com" <> _ = _url, opts ->
      send(parent, {:text, opts[:json]["text"]})
      {:ok, %{status: 200, body: %{"ok" => true}}}
    end)

    cron = %Cron{
      id: "follow",
      name: "Follow-ups",
      agent: "support",
      kind: "script",
      command: "echo hello there",
      schedule: "*/10 * * * *",
      timezone: "Etc/UTC",
      deliver: "conversation:slack:support:C1",
      enabled: true
    }

    Config.put_cron(cron)

    assert {:ok, "hello there"} = Pepe.Cron.run(cron, :scheduler)
    assert_receive {:text, "hello there"}, 1000
  end
end
