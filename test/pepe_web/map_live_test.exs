defmodule PepeWeb.MapLiveTest do
  use ExUnit.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Pepe.AgentMap
  alias Pepe.Config
  alias Pepe.Config.Agent

  @endpoint PepeWeb.Endpoint

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_map_live_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.RepoSetup.start!()

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    # A customer-facing agent that can message one with a terminal: the case the map exists for.
    :ok = Config.put_agent(%Agent{name: "default/ops", tools: ["bash", "db_query"]})
    :ok = Config.put_agent(%Agent{name: "default/front", tools: ["send_to_agent"], can_message: ["default/ops"]})
    Config.put_webhook("site-chat", %{"provider" => "chatwoot", "mode" => "support", "agent" => "default/front"})

    :ok
  end

  defp conn, do: %{build_conn() | host: "localhost"}

  test "flags the path from an open channel to an agent with a terminal" do
    assert [%{agent: "default/front", paths: [%{path: ["default/front", "default/ops"], powers: powers}]}] =
             AgentMap.build().findings

    assert powers == [:terminal, :database]
  end

  test "an admin channel is open only while nobody is listed as allowed to write" do
    hook = %{"provider" => "chatwoot", "mode" => "admin", "agent" => "default/front"}
    Config.put_webhook("site-chat", hook)
    assert [_] = AgentMap.build().findings

    Config.put_webhook("site-chat", Map.put(hook, "allowed_numbers", ["+5511999990000"]))
    assert AgentMap.build().findings == []

    Config.put_webhook("site-chat", %{hook | "provider" => "slack"})
    assert AgentMap.build().findings == []
  end

  test "without the tool to send, the permission is drawn but leads nowhere" do
    :ok = Config.put_agent(%Agent{name: "default/front", tools: [], can_message: ["default/ops"]})
    map = AgentMap.build()

    assert [%{kind: :unused}] = Enum.filter(map.links, &(&1.from == "default/front"))
    assert map.findings == []
  end

  test "an open bot with no trainers lets a stranger switch to any agent" do
    :ok = Config.put_agent(%Agent{name: "default/greeter"})
    Config.update(&Map.put(&1, "telegram", %{"bot_token" => "1:fake", "agent" => "default/greeter", "allowed_chats" => []}))

    assert %{level: :unasked, paths: paths} = Enum.find(AgentMap.build().findings, &(&1.agent == "default/greeter"))
    assert %{path: ["default/ops"], switch?: true} = Enum.find(paths, & &1.switch?)

    Config.update(&put_in(&1, ["telegram", "trainers"], [42]))
    refute Enum.find(AgentMap.build().findings, &(&1.agent == "default/greeter"))
  end

  test "a path that would stop for approval is told apart from one that runs unasked" do
    assert [%{level: :waits}] = AgentMap.build().findings

    # What comes from a webhook is untrusted, so a standing approval does not apply...
    :ok = Config.put_agent(%Agent{name: "default/ops", tools: ["bash"], auto_approve: ["bash"]})
    assert [%{level: :waits}] = AgentMap.build().findings

    # ...unless the agent was marked to act on it.
    :ok = Config.put_agent(%Agent{name: "default/ops", tools: ["bash"], auto_approve: ["bash"], trust_untrusted_content: true})
    assert [%{level: :unasked}] = AgentMap.build().findings
  end

  test "an open admin webhook lets the sender switch agent, within its project only" do
    :ok = Config.put_agent(%Agent{name: "default/greeter"})
    :ok = Config.put_agent(%Agent{name: "acme/ops", tools: ["bash"]})
    Config.put_webhook("door", %{"provider" => "chatwoot", "mode" => "admin", "agent" => "default/greeter"})

    assert %{paths: paths} = Enum.find(AgentMap.build().findings, &(&1.agent == "default/greeter"))
    assert Enum.any?(paths, &(&1.path == ["default/ops"] and &1.switch?))
    refute Enum.any?(paths, &("acme/ops" in &1.path))
  end

  test "an agent told to open a path by chat is warned about it" do
    :ok = Config.put_agent(%Agent{name: "default/front", tools: ["send_to_agent"]})
    admin = %Agent{name: "default/ops", can_manage: ["*"]}
    args = %{"action" => "allow_route", "target" => "default/front", "value" => "default/ops"}

    assert {:ok, message} = Pepe.Tools.ManageAgent.run(args, %{agent: admin})
    assert message =~ "WARNING"
    assert message =~ "reach default/ops"

    # Nothing new the second time.
    assert {:ok, again} = Pepe.Tools.ManageAgent.run(args, %{agent: admin})
    refute again =~ "WARNING"
  end

  test "a bound telegram chat is the team's own, a bound customer conversation is not" do
    :ok = Config.put_agent(%Agent{name: "default/helper", tools: ["bash"]})
    Config.bind_channel_agent("telegram:123", "default/helper")
    refute Enum.find(AgentMap.build().findings, &(&1.agent == "default/helper"))

    Config.bind_channel_agent("chatwoot:default/front:7", "default/helper")
    assert Enum.find(AgentMap.build().findings, &(&1.agent == "default/helper"))
  end

  test "every link an outside person can travel is red, whatever is at the end" do
    :ok = Config.put_agent(%Agent{name: "default/faq"})
    :ok = Config.put_agent(%Agent{name: "default/front", tools: ["send_to_agent"], can_message: ["default/ops", "default/faq"]})
    red = fn html -> length(String.split(html, "stroke-red-400")) - 1 end

    {:ok, view, html} = live(conn(), "/map")
    assert red.(html) == 2

    Config.put_webhook("site-chat", %{"provider" => "slack", "mode" => "admin", "agent" => "default/front"})
    assert red.(render_click(view, "refresh", %{})) == 0
  end

  test "a board card is a way to another agent" do
    :ok = Config.put_agent(%Agent{name: "default/front", tools: ["board"], can_message: ["default/ops"]})
    assert %{kind: :message} = Enum.find(AgentMap.build().links, &(&1.from == "default/front"))
  end

  test "an agent that runs something sensitive without approval says so, an unused grant does not" do
    :ok = Config.put_agent(%Agent{name: "default/free", tools: ["bash"], auto_approve: ["*"]})
    :ok = Config.put_agent(%Agent{name: "default/idle", auto_approve: ["*", "bash:none"]})
    by_name = Map.new(AgentMap.build().agents, &{&1.name, &1})
    assert by_name["default/free"].unasked?
    refute by_name["default/idle"].unasked?

    {:ok, _view, html} = live(conn(), "/map")
    assert html =~ "runs unasked"
    assert html =~ "Terminal with no approval: free."
  end

  test "conversations bound to one agent under two spellings are one line" do
    Config.bind_channel_agent("telegram:1", "default/ops")
    Config.update(&put_in(&1, ["channel_agents", "telegram:2"], "ops"))

    ops = Enum.find(AgentMap.build().agents, &(&1.name == "default/ops"))
    assert [%{count: 2}] = Enum.filter(ops.entries, &(&1.kind == :bound))
  end

  test "a hub sits first, two ways are one line, and cross links wait to be asked for" do
    tools = ["send_to_agent"]
    :ok = Config.put_agent(%Agent{name: "default/hub", tools: tools, can_message: ["default/a", "default/b"]})
    :ok = Config.put_agent(%Agent{name: "default/a", tools: tools, can_message: ["default/hub", "default/b"]})
    :ok = Config.put_agent(%Agent{name: "default/b", tools: tools, can_message: ["default/hub"]})
    Config.update(&Map.put(&1, "webhooks", %{}))
    paths = fn html -> length(String.split(html, "marker-end=")) - 1 end

    {:ok, view, html} = live(conn(), "/map")
    # hub-a and hub-b, one line each with a head at both ends, plus the setup's own link;
    # a-b waits.
    assert paths.(html) == 3
    assert length(String.split(html, "marker-start=")) - 1 == 2
    assert html =~ "1 link between agents is hidden"
    assert html =~ ~r/phx-value-agent="default\/hub"[^>]*style="left:24px/s

    assert paths.(render_click(view, "toggle_all", %{})) == 4
    assert paths.(render_click(view, "focus", %{"agent" => "default/b"})) == 2
  end

  test "a loop between agents is walked once" do
    :ok = Config.put_agent(%Agent{name: "default/ops", tools: ["bash", "send_to_agent"], can_message: ["default/front"]})

    assert [%{paths: [_]}] = AgentMap.build().findings
    {:ok, _view, html} = live(conn(), "/map")
    assert html =~ "ops"
  end

  test "draws the agents, the warning, and the links of the one clicked" do
    {:ok, view, html} = live(conn(), "/map")
    assert html =~ "Agent map"
    assert html =~ "Anyone on Chatwoot: site-chat can talk to front"
    assert html =~ "terminal, database"

    html = view |> element(~s(button[phx-value-agent="default/ops"][style])) |> render_click()
    assert html =~ "Gets messages from"
    assert html =~ "Tools (2/"
    refute html =~ "line-through"

    assert render_click(view, "toggle_off", %{}) =~ "line-through"
    refute render_click(view, "close", %{}) =~ "map-drawer"
  end

  test "compares who talks to whom and tool by tool" do
    {:ok, view, _html} = live(conn(), "/map")
    html = render_click(view, "view", %{"tab" => "table"})

    assert html =~ "Who talks to and manages whom"
    assert html =~ "db_query"
    refute html =~ "web_search"
    assert render_click(view, "toggle_off", %{}) =~ "web_search"
  end
end
