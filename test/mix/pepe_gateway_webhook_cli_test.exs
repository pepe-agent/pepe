defmodule Mix.Tasks.PepeGatewayWebhookCliTest do
  @moduledoc """
  `mix pepe gateway discord` and the attachment limit of `mix pepe gateway whatsapp`: the CLI
  half of options that also live in the dashboard and in `pepe setup`. Pins what is stored (the
  values the provider actually reads, as strings, like the dashboard writes them), that a
  connection with nothing to receive on is refused before it is written, and that the other
  provider's connections are never touched by a Discord command.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Pepe.Config

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_gw_webhook_cli_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.Test.MetaPlugin.install!()
    Pepe.RepoSetup.start!()

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp pepe(argv), do: capture_io(fn -> Mix.Tasks.Pepe.dispatch(argv) end)
  defp pepe_err(argv), do: capture_io(:stderr, fn -> Mix.Tasks.Pepe.dispatch(argv) end)

  describe "discord add" do
    test "a connection that reads channel messages stores what the gateway reads" do
      pepe([
        "gateway",
        "discord",
        "add",
        "chat",
        "--agent",
        "acme/support",
        "--gateway",
        "--bot-token",
        "${DISCORD_TOKEN}",
        "--max-attachment-mb",
        "8"
      ])

      entry = Config.get_webhook("chat")
      assert entry["provider"] == "discord"
      assert entry["agent"] == "acme/support"
      assert entry["mode"] == "support"

      assert entry["config"] == %{
               "bot_token" => "${DISCORD_TOKEN}",
               "receive_channel_messages" => "true",
               "max_attachment_mb" => "8"
             }

      # Active once the environment variable the token refers to is there to read.
      refute Pepe.Gateways.Discord.active?(entry)
      System.put_env("DISCORD_TOKEN", "the-token")
      on_exit(fn -> System.delete_env("DISCORD_TOKEN") end)
      assert Pepe.Gateways.Discord.active?(entry)
    end

    test "a slash-command connection needs no bot token and prints its endpoint" do
      out = pepe(["gateway", "discord", "add", "cmds", "--agent", "a", "--application-id", "123", "--public-key", "abcd"])

      # "root" is the actual default-project slug the webhook route resolves (regression:
      # this used to print the literal, non-existent "default" project instead).
      assert out =~ "/webhooks/root/discord/cmds"
      entry = Config.get_webhook("cmds")
      assert entry["config"] == %{"application_id" => "123", "public_key" => "abcd"}
      refute Pepe.Gateways.Discord.active?(entry)
    end

    test "--gateway without a token defaults to an env var reference named for the connection, not a hard error" do
      pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway"])

      assert Config.get_webhook("chat")["config"]["bot_token"] == "${DISCORD_BOT_TOKEN_CHAT}"
    end

    test "a --bot-token that isn't a ${ENV_VAR} reference or a vault ref is still accepted, with a warning" do
      out = pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway", "--bot-token", "sk-literal-value"])

      assert out =~ "doesn't look like a"
      assert Config.get_webhook("chat")["config"]["bot_token"] == "sk-literal-value"
    end

    test "a ${ENV_VAR} or vault-ref --bot-token draws no warning" do
      out = pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway", "--bot-token", "${MY_TOKEN}"])
      refute out =~ "doesn't look like a"

      pepe(["gateway", "discord", "remove", "chat"])

      out = pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway", "--bot-token", "exec:op read op://vault/item"])
      refute out =~ "doesn't look like a"
    end

    test "a connection with neither slash commands nor the gateway would receive nothing, so it is refused" do
      err = pepe_err(["gateway", "discord", "add", "chat", "--agent", "a"])

      assert err =~ "--application-id"
      assert Config.get_webhook("chat") == nil
    end

    test "an agent is required" do
      assert pepe_err(["gateway", "discord", "add", "chat", "--gateway", "--bot-token", "t"]) =~ "--agent"
    end

    test "a name already taken is refused" do
      pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway", "--bot-token", "t"])
      assert pepe_err(["gateway", "discord", "add", "chat", "--agent", "b", "--gateway", "--bot-token", "t"]) =~ "already exists"
      assert Config.get_webhook("chat")["agent"] == "a"
    end

    test "an admin connection reading channel messages from anyone draws a warning" do
      out = pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--mode", "admin", "--gateway", "--bot-token", "t"])
      assert out =~ "warning: this is an admin connection"
    end

    test "a support connection reading channel messages draws no such warning" do
      out = pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway", "--bot-token", "t"])
      refute out =~ "admin connection"
    end

    test "an admin connection with only slash commands (no --gateway) draws no such warning" do
      out =
        pepe(["gateway", "discord", "add", "cmds", "--agent", "a", "--mode", "admin", "--application-id", "123", "--public-key", "abcd"])

      refute out =~ "admin connection"
    end
  end

  describe "discord list, set-agent, remove" do
    setup do
      pepe(["gateway", "discord", "add", "chat", "--agent", "a", "--gateway", "--bot-token", "t"])
      pepe(["gateway", "whatsapp", "add", "wa", "--agent", "a", "--phone-number-id", "1"])
      :ok
    end

    test "list shows Discord connections and how they receive, and only those" do
      out = pepe(["gateway", "discord", "list"])

      assert out =~ "chat"
      assert out =~ "channel messages on"
      refute out =~ "wa"
    end

    test "set-agent rebinds it" do
      pepe(["gateway", "discord", "set-agent", "chat", "b"])
      assert Config.get_webhook("chat")["agent"] == "b"
    end

    test "it will not rebind or remove another provider's connection" do
      assert pepe_err(["gateway", "discord", "set-agent", "wa", "b"]) =~ "unknown discord connection"
      assert pepe_err(["gateway", "discord", "remove", "wa"]) =~ "unknown discord connection"
      assert Config.get_webhook("wa")["agent"] == "a"
    end

    test "remove deletes it" do
      pepe(["gateway", "discord", "remove", "chat"])
      assert Config.get_webhook("chat") == nil
    end
  end

  describe "whatsapp add --max-attachment-mb" do
    test "is stored the way the dashboard stores it" do
      pepe(["gateway", "whatsapp", "add", "wa", "--agent", "a", "--phone-number-id", "1", "--max-attachment-mb", "12"])
      assert Config.get_webhook("wa")["config"]["max_attachment_mb"] == "12"
    end

    test "is left out when not given, so the default applies" do
      pepe(["gateway", "whatsapp", "add", "wa", "--agent", "a", "--phone-number-id", "1"])
      refute Map.has_key?(Config.get_webhook("wa")["config"], "max_attachment_mb")
    end
  end

  describe "approvers" do
    setup do
      pepe(["gateway", "discord", "add", "chat", "--agent", "acme/support", "--gateway", "--bot-token", "${DISCORD_TOKEN}"])
      :ok
    end

    test "a connection starts with no approvers of its own, so it follows its trainers" do
      assert Config.get_webhook("chat")["approvers"] == nil
      assert pepe(["gateway", "approvers", "chat"]) =~ "no one"
    end

    test "--set stores the list, and a list of its own is not the trainers" do
      out = pepe(["gateway", "approvers", "chat", "--set", "U1,U2"])
      assert out =~ "U1, U2"
      assert Config.get_webhook("chat")["approvers"] == ["U1", "U2"]
      assert Config.get_webhook("chat")["trainers"] == []
    end

    test "--set * and --set none are explicit, and default goes back to following the trainers" do
      pepe(["gateway", "approvers", "chat", "--set", "*"])
      assert Config.get_webhook("chat")["approvers"] == ["*"]

      pepe(["gateway", "approvers", "chat", "--set", "none"])
      assert Config.get_webhook("chat")["approvers"] == []

      pepe(["gateway", "approvers", "chat", "--set", "default"])
      refute Map.has_key?(Config.get_webhook("chat"), "approvers")
    end

    test "an unknown connection is an error" do
      assert pepe_err(["gateway", "approvers", "nope"]) =~ "no connection named nope"
    end

    test "--approvers on add stores the list from the start" do
      pepe([
        "gateway",
        "discord",
        "add",
        "ops",
        "--agent",
        "acme/support",
        "--gateway",
        "--bot-token",
        "${DISCORD_TOKEN}",
        "--approvers",
        "U9"
      ])

      assert Config.get_webhook("ops")["approvers"] == ["U9"]
    end
  end
end
