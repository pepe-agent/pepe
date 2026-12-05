defmodule Pepe.PluginAccountsTest do
  use ExUnit.Case, async: false

  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Plugins.Accounts

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_accounts_#{System.unique_integer([:positive])}")
    dir = Path.join(home, "plugins/mail")
    File.mkdir_p!(dir)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    File.write!(
      Path.join(dir, "manifest.json"),
      Jason.encode!(%{
        "name" => "mail",
        "config" => [%{"key" => "client", "label" => "Client"}, %{"key" => "token", "label" => "Token", "per_account" => true}]
      })
    )

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    Config.put_plugin_config("mail", %{"client" => "shared", "token" => "main-token"})
    Config.put_agent(%Agent{name: "helper"})
    :ok
  end

  defp ctx, do: %{agent: Config.get_agent("helper")}

  test "a named account has its own credential and borrows only what is shared" do
    :ok = Accounts.put("mail", "sales", %{"token" => "sales-token"})
    :ok = Accounts.put("mail", "empty", %{})

    assert Accounts.list("mail") == ["empty", "sales"]
    assert Accounts.config("mail", "sales", "token") == "sales-token"
    assert Accounts.config("mail", "sales", "client") == "shared"
    # Never the default mailbox's token, and nothing at all for an account that is not there.
    assert Accounts.config("mail", "empty", "token") == nil
    assert Accounts.config("mail", "nope", "client") == nil
    assert Accounts.config("mail", "default", "token") == "main-token"
  end

  test "account names are plain, and a plugin without per_account fields takes none" do
    for name <- ["default", "*", "Sales", "a b", "../x", ""] do
      assert Accounts.put("mail", name, %{"token" => "t"}) == {:error, :invalid_name}
    end

    assert Accounts.put("other", "sales", %{}) == {:error, :unsupported}
  end

  test "an agent with nothing listed uses only the default account" do
    :ok = Accounts.put("mail", "sales", %{"token" => "s"})

    assert Accounts.allowed("mail", ctx()) == ["default"]
    assert Accounts.allowed("mail", %{}) == ["default"]
    assert Accounts.resolve("mail", nil, ctx()) == {:ok, "default"}
    assert {:error, message} = Accounts.resolve("mail", "sales", ctx())
    refute message =~ "use one of: default, sales"
    assert Accounts.parameter("mail", ctx()) == nil
  end

  test "granting, choosing and taking away accounts" do
    :ok = Accounts.put("mail", "sales", %{"token" => "s"})
    :ok = Accounts.put("mail", "support", %{"token" => "p"})

    Config.allow_account("helper", "mail", "sales")
    assert Accounts.allowed("mail", ctx()) == ["default", "sales"]
    assert %{"enum" => ["default", "sales"]} = Accounts.parameter("mail", ctx())

    Config.deny_account("helper", "mail", "default")
    assert Accounts.resolve("mail", nil, ctx()) == {:ok, "sales"}
    assert {:error, _} = Accounts.resolve("mail", "default", ctx())

    Config.allow_account("helper", "mail", "support")
    assert {:error, "say which" <> _} = Accounts.resolve("mail", nil, ctx())

    Config.deny_account("helper", "mail", "sales")
    Config.deny_account("helper", "mail", "support")
    assert Accounts.allowed("mail", ctx()) == []
    assert {:error, _} = Accounts.resolve("mail", nil, ctx())

    Config.allow_account("helper", "mail", "default")
    assert Config.get_agent("helper").plugin_accounts == %{}
  end

  test "* covers accounts added later" do
    Config.allow_account("helper", "mail", "*")
    :ok = Accounts.put("mail", "later", %{"token" => "l"})

    assert Accounts.allowed("mail", ctx()) == ["default", "later"]

    # Taking one away from "*" really takes it away.
    Config.deny_account("helper", "mail", "later")
    assert Accounts.allowed("mail", ctx()) == ["default"]
  end

  test "a deleted account takes its grants with it" do
    :ok = Accounts.put("mail", "sales", %{"token" => "s"})
    Config.allow_account("helper", "mail", "sales")

    assert Accounts.delete("mail", "sales") == :ok
    :ok = Accounts.put("mail", "sales", %{"token" => "someone else"})

    assert Accounts.allowed("mail", ctx()) == ["default"]
    assert Accounts.delete("mail", "nope") == {:error, :unknown_account}
  end

  test "grants that cannot be read mean no account, not the default one" do
    for {grants, allowed} <- [{%{"mail" => "sales"}, []}, {%{"mail" => nil}, []}, {["mail"], []}, {nil, ["default"]}] do
      agent = Agent.from_map(%{"name" => "x", "plugin_accounts" => grants})
      assert Accounts.allowed("mail", %{agent: agent}) == allowed
    end
  end

  test "creating never overwrites, and changing never brings a deleted account back" do
    :ok = Accounts.create("mail", "sales", %{"token" => "s"})
    assert Accounts.create("mail", "sales", %{"token" => "other"}) == {:error, :already_exists}
    assert Accounts.config("mail", "sales", "token") == "s"
    assert Accounts.change("mail", "gone", %{"token" => "t"}) == {:error, :unknown_account}
    assert Accounts.list("mail") == ["sales"]
  end

  test "giving the default back works on an agent whose grants were unreadable" do
    Config.put_agent(%{Config.get_agent("helper") | plugin_accounts: %{Accounts.unreadable() => []}})
    Config.allow_account("helper", "mail", "default")

    assert Accounts.allowed("mail", ctx()) == ["default"]
    assert Accounts.allowed("other", ctx()) == []
  end

  test "changing an account merges, and an empty value removes" do
    :ok = Accounts.put("mail", "sales", %{"token" => "s", "client" => "own"})
    :ok = Accounts.put("mail", "sales", %{"client" => ""})

    assert Accounts.saved("mail", "sales") == %{"token" => "s"}
    assert Pepe.Plugins.config("mail", "token") == "main-token"
  end
end
