defmodule PepeWeb.AgentsLiveHttpToolsTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Config.Model

  @endpoint PepeWeb.Endpoint

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_agentshttp_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.RepoSetup.start!()

    Config.put_model(%Model{name: "primary", base_url: "https://x", model: "gpt-a"})
    Config.put_http_tool("send_pin", %{"url" => "https://hooks.example.com/pin", "description" => "Send a PIN"})
    Config.put_agent(%Agent{name: "assistant", model: "primary", tools: ["http__send_pin", "mcp__crm__find"]})

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp conn, do: %{build_conn() | host: "localhost"}

  test "fixed HTTP calls are offered as tools, and saving keeps every grant the agent holds" do
    {:ok, view, _html} = live(conn(), "/agents")
    html = render_click(view, "agent_edit", %{"name" => "assistant"})

    assert html =~ ~s(value="http__send_pin")
    assert html =~ "Send a PIN"

    # Unchecking keeps the box, so it can be checked again before saving.
    unchecked = view |> form("form[phx-submit=agent_save]") |> render_change(%{"tools" => ["http__send_pin"]})
    assert unchecked =~ ~s(value="mcp__crm__find")
    view |> form("form[phx-submit=agent_save]") |> render_change(%{"tools" => ["http__send_pin", "mcp__crm__find"]})

    view
    |> form("form[phx-submit=agent_save]", %{"agent" => %{"name" => "assistant"}})
    |> render_submit()

    assert Enum.sort(Config.get_agent("assistant").tools) == ["http__send_pin", "mcp__crm__find"]
  end
end
