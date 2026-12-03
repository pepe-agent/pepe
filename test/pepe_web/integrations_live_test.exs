defmodule PepeWeb.IntegrationsLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Pepe.Config

  @endpoint PepeWeb.Endpoint

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_integrations_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = Map.new(~w(PEPE_HOME PEPE_PUBLIC_URL PHX_HOST), &{&1, System.get_env(&1)})
    System.put_env("PEPE_HOME", home)
    # A public address set in the developer's shell would replace the one these tests look for.
    Enum.each(~w(PEPE_PUBLIC_URL PHX_HOST), &System.delete_env/1)

    # install the Chatwoot channel plugin so its provider shows up
    {:ok, "chatwoot", _} = Pepe.Plugins.install("examples/plugins/chatwoot")

    Config.put_agent(%Config.Agent{name: "assistant", system_prompt: "hi"})

    on_exit(fn ->
      Enum.each(prev, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)

      File.rm_rf(home)
    end)

    :ok
  end

  defp conn, do: %{build_conn() | host: "localhost"}

  test "lists the Chatwoot provider" do
    {:ok, _view, html} = live(conn(), "/integrations")
    assert html =~ "Chatwoot"
  end

  test "creating a connection persists a webhook entry and shows its URL" do
    {:ok, view, _html} = live(conn(), "/integrations")

    # open the new-connection form for Chatwoot (event lives on the shared component)
    view |> element("button[phx-value-name='chatwoot']") |> render_click()

    html =
      view
      |> form("form[phx-submit=save]", %{
        "slug" => "acme",
        "agent" => "default/assistant",
        "mode" => "support",
        "project" => "default",
        "cfg" => %{
          "base_url" => "https://app.chatwoot.com",
          "account_id" => "42",
          "api_token" => "${CHATWOOT_TOKEN}"
        }
      })
      |> render_submit()

    entry = Config.get_webhook("acme")
    assert entry["provider"] == "chatwoot"
    assert entry["agent"] == "default/assistant"
    assert entry["config"]["base_url"] == "https://app.chatwoot.com"
    assert entry["config"]["account_id"] == "42"
    assert entry["config"]["api_token"] == "${CHATWOOT_TOKEN}"

    # back on the list, the webhook URL is shown for pasting into the provider
    assert html =~ "/webhooks/"
    assert html =~ "chatwoot/acme"
  end

  test "the default for who can train says only what applies to the chosen mode" do
    {:ok, view, _} = live(conn(), "/integrations")
    html = view |> element("button[phx-value-name='chatwoot']") |> render_click()

    assert html =~ "Default in Support mode: no one"
    refute html =~ "Default in Admin mode"

    html = view |> form("form[phx-submit=save]", %{"mode" => "admin"}) |> render_change()
    assert html =~ "Default in Admin mode: everyone"
  end

  test "the webhook URL uses the address the dashboard was opened on, and says so when it cannot" do
    Pepe.Config.put_webhook("cw", %{"provider" => "chatwoot", "agent" => "a", "mode" => "support", "config" => %{}})

    # The dashboard only answers to a name it was told about.
    Pepe.Config.save(Map.put(Pepe.Config.load(), "dashboard", %{"allowed_hosts" => ["pepe.example.com"]}))

    {:ok, _view, html} = live(%{conn() | host: "pepe.example.com"}, "/integrations")
    assert html =~ "http://pepe.example.com/webhooks/root/chatwoot/cw"
    refute html =~ "replace YOUR_HOST"

    {:ok, _view, html} = live(%{conn() | host: "localhost"}, "/integrations")
    assert html =~ "https://YOUR_HOST/webhooks/root/chatwoot/cw"
    assert html =~ "replace YOUR_HOST"
  end
end
