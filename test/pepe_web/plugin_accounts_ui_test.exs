defmodule PepeWeb.PluginAccountsUiTest do
  @moduledoc "Adding a plugin's accounts on the Plugins page and giving them to an agent."
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Plugins.Accounts

  @endpoint PepeWeb.Endpoint

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_accounts_ui_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.RepoSetup.start!()
    {:ok, "google", _} = Pepe.Plugins.install("examples/plugins/google")
    Config.put_agent(%Agent{name: "assistant"})

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp conn, do: %{build_conn() | host: "localhost"}

  test "an account is added, changed and deleted from the plugin's Configure dialog" do
    Config.put_plugin_config("google", %{"client_id" => "shared"})
    {:ok, view, _html} = live(conn(), "/plugins")
    render_click(view, "configure", %{"name" => "google"})

    view |> element("button", "Add an account") |> render_click()

    view
    |> form("#plugin-accounts-google-form", %{"account" => "Bad Name"})
    |> render_submit()

    assert Accounts.list("google") == []

    view
    |> form("#plugin-accounts-google-form", %{"account" => "sales", "cfg" => %{"refresh_token" => "${SALES}"}})
    |> render_submit()

    assert Accounts.saved("google", "sales") == %{"refresh_token" => "${SALES}"}

    # Saving the default account's form leaves the others alone.
    view |> form("#plugin-settings", %{"cfg" => %{"client_id" => "new"}}) |> render_submit()
    assert Accounts.list("google") == ["sales"]

    render_click(view, "configure", %{"name" => "google"})
    view |> element(~s(button[phx-click="delete"][phx-value-name="sales"])) |> render_click()
    assert Accounts.list("google") == []
  end

  test "saving an editor left open does not give back an account taken away meanwhile" do
    :ok = Accounts.put("google", "sales", %{"refresh_token" => "r"})
    Config.allow_account("assistant", "google", "sales")
    {:ok, view, _html} = live(conn(), "/agents")
    render_click(view, "agent_edit", %{"name" => "assistant"})

    Config.deny_account("assistant", "google", "sales")
    view |> form("#agent-form") |> render_submit()

    assert Config.get_agent("assistant").plugin_accounts == %{}
  end

  test "an agent left with no account can still be given the default back" do
    :ok = Accounts.put("google", "sales", %{"refresh_token" => "r"})
    Config.deny_account("assistant", "google", "default")
    :ok = Accounts.delete("google", "sales")
    {:ok, view, _html} = live(conn(), "/agents")
    render_click(view, "agent_edit", %{"name" => "assistant"})

    # The boxes stay on screen after the change, so what is checked is what Save posts.
    html = view |> form("#agent-form", %{"plugin_accounts" => %{"google" => ["", "default"]}}) |> render_change()
    assert html =~ "agent-accounts-google"

    view |> form("#agent-form") |> render_submit()
    assert Config.get_agent("assistant").plugin_accounts == %{}
  end

  test "the agent form gives accounts to an agent, and saving it unchanged grants nothing" do
    {:ok, view, html} = live(conn(), "/agents")
    refute html =~ "agent-accounts-google"

    :ok = Accounts.put("google", "sales", %{"refresh_token" => "r"})
    html = render_click(view, "agent_edit", %{"name" => "assistant"})
    assert html =~ "agent-accounts-google"

    view |> form("#agent-form") |> render_submit()
    assert Config.get_agent("assistant").plugin_accounts == %{}

    render_click(view, "agent_edit", %{"name" => "assistant"})
    view |> form("#agent-form", %{"plugin_accounts" => %{"google" => ["", "sales"]}}) |> render_submit()
    assert Config.get_agent("assistant").plugin_accounts == %{"google" => ["sales"]}

    # Under "All" the single boxes are gone, so unchecking it cannot leave them all granted.
    Config.allow_account("assistant", "google", "*")
    html = render_click(view, "agent_edit", %{"name" => "assistant"})
    refute html =~ ~s(value="sales")
    view |> form("#agent-form", %{"plugin_accounts" => %{"google" => [""]}}) |> render_submit()
    assert Config.get_agent("assistant").plugin_accounts == %{"google" => []}
  end
end
