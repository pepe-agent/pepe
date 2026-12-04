defmodule Mix.Tasks.PepeChannelCliTest do
  @moduledoc """
  `pepe gateway CHANNEL` for any webhook channel, built from the fields its provider declares,
  and `pepe plugin config` for the settings a plugin declares in its manifest.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Pepe.Config

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_channel_cli_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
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

  describe "a built in channel" do
    test "keeps the defaults its own command used to apply" do
      out = pepe(["gateway", "whatsapp", "add", "my-line", "--agent", "a", "--phone-number-id", "1"])

      assert Config.get_webhook("my-line")["config"] == %{
               "phone_number_id" => "1",
               "access_token" => "${WA_TOKEN_MY_LINE}",
               "app_secret" => "${WA_APP_SECRET_MY_LINE}",
               "verify_token" => "my-line"
             }

      assert %{"mode" => "support", "trainers" => [], "ephemeral" => true, "commands" => false} = Config.get_webhook("my-line")
      assert out =~ "/webhooks/root/whatsapp/my-line"
      assert out =~ "${WA_TOKEN_MY_LINE}"
    end

    test "a blank trainers list means nobody, not the permissive default" do
      pepe(["gateway", "whatsapp", "add", "wa", "--agent", "a", "--phone-number-id", "1", "--mode", "admin", "--trainers", ""])

      assert Config.get_webhook("wa")["trainers"] == []
    end

    test "refuses to create one without a required field" do
      assert pepe_err(["gateway", "whatsapp", "add", "wa", "--agent", "a"]) =~ "--phone-number-id"
      assert Config.get_webhook("wa") == nil
    end

    test "refuses a field the channel does not have" do
      assert pepe_err(["gateway", "whatsapp", "add", "wa", "--agent", "a", "--nope", "1"]) =~ "--nope"
      assert Config.get_webhook("wa") == nil
    end
  end

  describe "a channel that declares no fields" do
    setup %{} do
      dir = Path.join(System.get_env("PEPE_HOME"), "plugins/bare")
      File.mkdir_p!(dir)

      File.write!(Path.join(dir, "bare.exs"), """
      defmodule Pepe.Plugins.BareChannel do
        @behaviour Pepe.Webhooks.Provider
        def name, do: "bare"
        def verify(_config, _params), do: :error
        def authenticate(_config, _raw, _headers), do: :ok
        def parse(_payload), do: :ignore
        def deliver(_config, _to, _text), do: :ok
      end
      """)

      File.write!(Path.join(dir, "manifest.json"), ~s({"name":"bare","version":"0.1.0","files":["bare.exs"],"provides":["channel:bare"]}))
      :ok
    end

    test "is still set up from the common options" do
      assert pepe(["gateway", "bare", "help"]) =~ "bare connections"
      pepe(["gateway", "bare", "add", "b", "--agent", "a"])
      assert Config.get_webhook("b")["agent"] == "a"
    end
  end

  describe "a plugin channel" do
    setup do
      {:ok, "chatwoot", _} = Pepe.Plugins.install("examples/plugins/chatwoot")
      :ok
    end

    test "is set up the same way, and a literal secret is warned about but not echoed" do
      out =
        pepe(["gateway", "chatwoot", "add", "cw", "--agent", "a", "--base-url", "https://cw.example", "--api-token", "literal-secret"])

      assert Config.get_webhook("cw")["config"] == %{"base_url" => "https://cw.example", "api_token" => "literal-secret"}
      assert out =~ "--api-token is not a ${ENV_VAR} reference"
      refute out =~ "literal-secret"
    end

    test "lists, rebinds and removes only its own connections" do
      pepe(["gateway", "chatwoot", "add", "cw", "--agent", "a"])
      pepe(["gateway", "whatsapp", "add", "wa", "--agent", "a", "--phone-number-id", "1"])

      out = pepe(["gateway", "chatwoot", "list"])
      assert out =~ "cw"
      refute out =~ "wa "

      assert pepe_err(["gateway", "chatwoot", "remove", "wa"]) =~ "unknown chatwoot connection"
      pepe(["gateway", "chatwoot", "set-agent", "cw", "b"])
      assert Config.get_webhook("cw")["agent"] == "b"
      pepe(["gateway", "chatwoot", "remove", "cw"])
      assert Config.get_webhook("cw") == nil
    end

    test "help names its fields" do
      assert pepe(["gateway", "chatwoot", "help"]) =~ "--webhook-secret"
    end
  end

  test "an unknown channel says which exist" do
    assert pepe_err(["gateway", "nothing", "list"]) =~ "whatsapp"
  end

  describe "plugin config" do
    setup do
      {:ok, name, _} = Pepe.Plugins.install("examples/plugins/google", force: true)
      %{name: name, key: hd(Pepe.Plugins.config_schema(name))["key"]}
    end

    test "sets, shows and removes a setting", %{name: name, key: key} do
      flag = "--" <> String.replace(key, "_", "-")

      pepe(["plugin", "config", name, flag, "${SOME_VAR}"])
      assert Config.plugin_config(name) == %{key => "${SOME_VAR}"}
      assert pepe(["plugin", "config", name]) =~ "${SOME_VAR}"

      pepe(["plugin", "config", name, flag, ""])
      assert Config.plugin_config(name) == %{}
    end

    test "refuses a setting the plugin does not declare", %{name: name} do
      assert pepe_err(["plugin", "config", name, "--nope", "1"]) =~ "--nope"
      assert Config.plugin_config(name) == %{}
    end

    test "a channel is pointed at the gateway command" do
      {:ok, "chatwoot", _} = Pepe.Plugins.install("examples/plugins/chatwoot")
      assert pepe_err(["plugin", "config", "chatwoot"]) =~ "no settings of its own"
    end
  end
end
