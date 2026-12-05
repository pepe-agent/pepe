defmodule Mix.Tasks.PepePluginAccountCliTest do
  @moduledoc "`pepe plugin account` and the matching `manage_agent` actions."
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Plugins.Accounts
  alias Pepe.Tools.ManageAgent

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_account_cli_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.RepoSetup.start!()
    {:ok, "google", _} = Pepe.Plugins.install("examples/plugins/google")
    Config.put_agent(%Agent{name: "boss", can_manage: ["*"]})
    Config.put_agent(%Agent{name: "seller"})

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp pepe(argv), do: capture_io(fn -> Mix.Tasks.Pepe.dispatch(argv) end)
  defp pepe_err(argv), do: capture_io(:stderr, fn -> Mix.Tasks.Pepe.dispatch(argv) end)

  test "adds an account, hands it out, lists it and removes it" do
    out = pepe(["plugin", "account", "google", "set", "sales", "--client-id", "own"])
    assert out =~ "still needs --refresh-token"

    out = pepe(["plugin", "account", "google", "set", "sales", "--refresh-token", "literal-token"])
    refute out =~ "literal-token"
    assert Accounts.saved("google", "sales") == %{"client_id" => "own", "refresh_token" => "literal-token"}

    assert pepe(["plugin", "account", "google", "allow", "sales", "seller"]) =~ "default, sales"
    out = pepe(["plugin", "account", "google", "list"])
    assert out =~ "seller"
    refute out =~ "literal-token"

    pepe(["plugin", "account", "google", "deny", "default", "seller"])
    assert Config.get_agent("seller").plugin_accounts == %{"google" => ["sales"]}

    pepe(["plugin", "account", "google", "remove", "sales"])
    assert Accounts.list("google") == []
    assert Config.get_agent("seller").plugin_accounts == %{"google" => []}
  end

  test "refuses what is not there" do
    assert pepe_err(["plugin", "account", "google", "allow", "ghost", "seller"]) =~ "no account named ghost"
    assert pepe_err(["plugin", "account", "google", "set", "default"]) =~ "account name"
    assert pepe_err(["plugin", "account", "nothing", "list"]) =~ "does not take several accounts"
  end

  test "renaming itself mid-turn, or creating a helper, does not bring an account back" do
    :ok = Accounts.put("google", "sales", %{"refresh_token" => "r"})
    Config.allow_account("boss", "google", "sales")
    Config.deny_account("boss", "google", "default")
    # The copy the turn started with.
    ctx = %{agent: Config.get_agent("boss")}

    assert {:ok, _} = ManageAgent.run(%{"action" => "create", "target" => "helper"}, ctx)
    assert Accounts.allowed("google", %{agent: Config.get_agent("helper")}) == []

    assert {:ok, _} = ManageAgent.run(%{"action" => "rename", "target" => "boss", "value" => "boss2"}, ctx)
    args = %{"action" => "allow_account", "target" => "boss2", "value" => "google:default"}
    assert {:error, _} = ManageAgent.run(args, ctx)
  end

  test "extracting a project takes only the mailboxes its agents use" do
    :ok = Accounts.put("google", "mine", %{"refresh_token" => "literal"})
    :ok = Accounts.put("google", "theirs", %{"refresh_token" => "other"})
    Config.put_agent(%Agent{name: "acme/clerk"})
    Config.allow_account("acme/clerk", "google", "mine")

    assert {:ok, extracted, %{literal_secrets: literal}} = Config.extract_config("acme")
    assert Map.keys(extracted["plugins"]["google"]["accounts"]) == ["mine"]
    assert "plugin_account:google/mine" in literal
  end

  test "an agent hands out only an account it may use itself" do
    :ok = Accounts.put("google", "sales", %{"refresh_token" => "r"})
    args = %{"action" => "allow_account", "target" => "seller", "value" => "google:sales"}
    run = fn -> ManageAgent.run(args, %{agent: Config.get_agent("boss")}) end

    # Managing everybody is not holding everybody's mailbox, not even for itself.
    assert {:error, _} = run.()
    assert {:error, _} = ManageAgent.run(%{args | "target" => "boss"}, %{agent: Config.get_agent("boss")})

    Config.allow_account("boss", "google", "sales")
    assert {:ok, _} = run.()
    assert Config.get_agent("seller").plugin_accounts == %{"google" => ["default", "sales"]}

    assert {:ok, _} = ManageAgent.run(%{args | "action" => "deny_account"}, %{agent: Config.get_agent("boss")})
    assert Config.get_agent("seller").plugin_accounts == %{}
  end
end
