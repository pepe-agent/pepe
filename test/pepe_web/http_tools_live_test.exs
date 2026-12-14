defmodule PepeWeb.HttpToolsLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Pepe.Config

  @endpoint PepeWeb.Endpoint

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_httplive_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp conn, do: %{build_conn() | host: "localhost"}

  defp definition do
    %{
      "description" => "Send a one-time PIN.",
      "url" => "https://hooks.example.com/secret-path-123",
      "method" => "POST",
      "headers" => %{"Authorization" => "Bearer ${N8N_TOKEN}"},
      "params" => %{"email" => %{"type" => "string", "required" => true}}
    }
  end

  test "shows an empty state with nothing configured" do
    {:ok, _view, html} = live(conn(), "/http")
    assert html =~ "No HTTP calls yet"
  end

  test "lists a call by host and never shows the path or the key" do
    Config.put_http_tool("send_pin", definition())

    {:ok, _view, html} = live(conn(), "/http")

    assert html =~ "send_pin"
    assert html =~ "http__send_pin"
    assert html =~ "hooks.example.com"
    refute html =~ "secret-path-123"
    refute html =~ "N8N_TOKEN"
  end

  test "saving a new call stores it the way the terminal would" do
    {:ok, view, _html} = live(conn(), "/http")
    render_click(view, "tool_new", %{})

    render_submit(view, "tool_save", %{
      "tool" => %{
        "name" => "send_pin",
        "url" => "https://hooks.example.com/p",
        "method" => "POST",
        "description" => "Send a PIN",
        "headers" => "Authorization: Bearer ${N8N_TOKEN}",
        "params" => "email:string:required:Registered e-mail\nattempt:integer"
      }
    })

    saved = Config.http_tools()["send_pin"]
    assert saved["url"] == "https://hooks.example.com/p"
    assert saved["headers"] == %{"Authorization" => "Bearer ${N8N_TOKEN}"}

    assert saved["params"] == %{
             "email" => %{"type" => "string", "required" => true, "description" => "Registered e-mail"},
             "attempt" => %{"type" => "integer"}
           }
  end

  test "a name or address that would not work is refused and nothing is saved" do
    {:ok, view, _html} = live(conn(), "/http")
    render_click(view, "tool_new", %{})

    html =
      render_submit(view, "tool_save", %{
        "tool" => %{"name" => "Send PIN", "url" => "https://h.example.com", "method" => "POST", "description" => "d"}
      })

    assert html =~ "lowercase words"
    assert Config.http_tools() == %{}
  end

  test "editing puts the saved call back in the form, and removing deletes it" do
    Config.put_http_tool("send_pin", definition())

    {:ok, view, _html} = live(conn(), "/http")
    html = render_click(view, "tool_edit", %{"name" => "send_pin"})

    assert html =~ "email:string:required"
    assert html =~ "Authorization: Bearer ${N8N_TOKEN}"

    render_click(view, "tool_cancel", %{})
    render_click(view, "tool_remove", %{"name" => "send_pin"})
    assert Config.http_tools() == %{}
  end

  test "a credential is set up once, picked on a call, and its typed password never comes back" do
    {:ok, view, _html} = live(conn(), "/http")
    render_click(view, "credential_new", %{})

    render_submit(view, "credential_save", %{
      "credential" => %{"name" => "n8n", "type" => "basic", "username" => "app", "password" => "typed-in-pass"}
    })

    assert Config.http_credentials()["n8n"]["password"] == "typed-in-pass"

    html = render_click(view, "credential_edit", %{"name" => "n8n"})
    refute html =~ "typed-in-pass"

    render_submit(view, "credential_save", %{"credential" => %{"type" => "basic", "username" => "app2", "password" => ""}})
    assert Config.http_credentials()["n8n"] == %{"type" => "basic", "username" => "app2", "password" => "typed-in-pass"}

    render_click(view, "tool_new", %{})

    render_submit(view, "tool_save", %{
      "tool" => %{"name" => "send_pin", "url" => "https://hooks.example.com/p", "description" => "Send", "credential" => "n8n"}
    })

    assert Config.http_tools()["send_pin"]["credential"] == "n8n"

    assert render_click(view, "credential_remove", %{"name" => "n8n"}) =~ "send_pin"
    assert Config.http_credentials()["n8n"]
  end
end
