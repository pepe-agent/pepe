defmodule Pepe.Tools.ManageAgentTest do
  use ExUnit.Case, async: false

  alias Pepe.Agent.Workspace
  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Tools.ManageAgent

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_mga_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)
    Pepe.RepoSetup.start!()

    Config.put_agent(%Agent{name: "sales", system_prompt: "x", tools: ["read_file"]})
    Config.put_agent(%Agent{name: "hr", system_prompt: "x", tools: []})

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp ctx(can_manage), do: %{agent: %Agent{name: "admin", can_manage: can_manage}}

  describe "can_manage?/2 semantics" do
    test "nil = itself only" do
      a = %Agent{name: "admin", can_manage: nil}
      assert Config.can_manage?(a, "admin")
      refute Config.can_manage?(a, "sales")
    end

    test "[] = nobody, not even itself" do
      a = %Agent{name: "admin", can_manage: []}
      refute Config.can_manage?(a, "admin")
      refute Config.can_manage?(a, "sales")
    end

    test "[names] = exactly those (self only if listed)" do
      a = %Agent{name: "admin", can_manage: ["sales"]}
      assert Config.can_manage?(a, "sales")
      refute Config.can_manage?(a, "hr")
      refute Config.can_manage?(a, "admin")
    end

    test "[\"*\"] = everyone" do
      a = %Agent{name: "admin", can_manage: ["*"]}
      assert Config.can_manage?(a, "sales")
      assert Config.can_manage?(a, "anything")
    end
  end

  test "refuses to act on an agent outside the manager's scope" do
    assert {:error, msg} =
             ManageAgent.run(%{"action" => "get", "target" => "sales"}, ctx(["hr"]))

    assert msg =~ "isn't available"
    refute msg =~ "not allowed"
  end

  test "grants and revokes a tool on a managed agent" do
    assert {:ok, _} =
             ManageAgent.run(
               %{"action" => "add_tool", "target" => "sales", "value" => "web_search"},
               ctx(["sales"])
             )

    assert "web_search" in Config.get_agent("sales").tools

    assert {:ok, _} =
             ManageAgent.run(
               %{"action" => "remove_tool", "target" => "sales", "value" => "web_search"},
               ctx(["sales"])
             )

    refute "web_search" in Config.get_agent("sales").tools
  end

  test "rejects an unknown tool" do
    assert {:error, msg} =
             ManageAgent.run(
               %{"action" => "add_tool", "target" => "sales", "value" => "nope"},
               ctx(["sales"])
             )

    assert msg =~ "unknown tool"
  end

  describe "rename (folded in from the old standalone rename_agent tool)" do
    test "an ordinary agent may rename itself" do
      Config.put_agent(%Agent{name: "mover", system_prompt: "m"})
      File.mkdir_p!(Workspace.dir("mover"))
      File.write!(Path.join(Workspace.dir("mover"), "SOUL.md"), "persona")

      ctx = %{agent: %Agent{name: "mover"}}
      assert {:ok, _} = ManageAgent.run(%{"action" => "rename", "target" => "mover", "value" => "renamed"}, ctx)

      assert Config.get_agent("mover") == nil
      assert Config.get_agent("renamed").system_prompt == "m"
      assert File.read!(Path.join(Workspace.dir("renamed"), "SOUL.md")) == "persona"
    end

    test "an admin with can_manage authority may rename another agent" do
      ctx = ctx(["sales"])
      assert {:ok, _} = ManageAgent.run(%{"action" => "rename", "target" => "sales", "value" => "renamed"}, ctx)
      assert Config.get_agent("sales") == nil
      assert Config.get_agent("renamed")
    end

    test "an agent explicitly locked out of self-management (can_manage: []) can't rename itself" do
      Config.put_agent(%Agent{name: "mover", system_prompt: "m", can_manage: []})
      ctx = %{agent: %Agent{name: "mover", can_manage: []}}

      assert {:error, msg} = ManageAgent.run(%{"action" => "rename", "target" => "mover", "value" => "renamed"}, ctx)
      assert msg =~ "isn't available"
      assert Config.get_agent("mover") != nil
    end

    test "renaming onto a colliding name is refused and never moves the workspace directory" do
      Config.put_agent(%Agent{name: "target", system_prompt: "t"})
      File.mkdir_p!(Workspace.dir("sales"))
      File.mkdir_p!(Workspace.dir("target"))
      File.write!(Path.join(Workspace.dir("sales"), "SOUL.md"), "i am sales")
      File.write!(Path.join(Workspace.dir("target"), "SOUL.md"), "i am target")

      ctx = ctx(["sales"])
      assert {:error, _} = ManageAgent.run(%{"action" => "rename", "target" => "sales", "value" => "target"}, ctx)

      assert Config.get_agent("sales").system_prompt == "x"
      assert Config.get_agent("target").system_prompt == "t"
      assert File.read!(Path.join(Workspace.dir("sales"), "SOUL.md")) == "i am sales"
      assert File.read!(Path.join(Workspace.dir("target"), "SOUL.md")) == "i am target"
    end

    test "a value naming a different project is refused, not silently truncated and applied in the original project" do
      :ok = Config.add_project("acme")
      ctx = ctx(["sales"])

      assert {:error, msg} = ManageAgent.run(%{"action" => "rename", "target" => "sales", "value" => "acme/sales"}, ctx)
      assert msg =~ "different"

      # Nothing changed - "sales" is neither renamed to "acme/sales" nor silently
      # truncated and renamed to a bare "sales" (a no-op that would still lose the ask).
      assert Config.get_agent("sales").system_prompt == "x"
      refute Config.get_agent("acme/sales")
    end

    test "renaming to an invalid name is refused without touching the filesystem" do
      File.mkdir_p!(Workspace.dir("sales"))
      File.write!(Path.join(Workspace.dir("sales"), "SOUL.md"), "i am sales")

      ctx = ctx(["sales"])
      assert {:error, _} = ManageAgent.run(%{"action" => "rename", "target" => "sales", "value" => "../../pwn"}, ctx)

      assert Config.get_agent("sales").system_prompt == "x"
      assert File.read!(Path.join(Workspace.dir("sales"), "SOUL.md")) == "i am sales"
    end
  end

  describe "allow_route / deny_route (folded in from the old standalone set_route tool)" do
    test "allow_route adds a directed route from target to value" do
      ctx = ctx(["sales"])
      assert {:ok, msg} = ManageAgent.run(%{"action" => "allow_route", "target" => "sales", "value" => "hr"}, ctx)
      assert msg =~ "sales can now message hr"
      assert Config.get_agent("sales").can_message == ["default/hr"]
      # Directed: hr -> sales was not created.
      assert Config.get_agent("hr").can_message == []
    end

    test "deny_route removes a route" do
      Config.allow_message("sales", "hr")
      ctx = ctx(["sales"])
      assert {:ok, msg} = ManageAgent.run(%{"action" => "deny_route", "target" => "sales", "value" => "hr"}, ctx)
      assert msg =~ "Removed route sales -> hr"
      assert Config.get_agent("sales").can_message == []
    end

    test "rejects an unknown recipient" do
      ctx = ctx(["sales"])
      assert {:error, msg} = ManageAgent.run(%{"action" => "allow_route", "target" => "sales", "value" => "ghost"}, ctx)
      assert msg =~ "Unknown agent: ghost"
    end

    test "refuses to edit routing for an agent outside the manager's scope - this is exactly the bug the fold-in fixed" do
      ctx = ctx(["hr"])
      assert {:error, msg} = ManageAgent.run(%{"action" => "allow_route", "target" => "sales", "value" => "hr"}, ctx)
      assert msg =~ "isn't available"
      assert Config.get_agent("sales").can_message == []
    end

    test "a super-admin naming a target that doesn't exist gets an error, not a false success" do
      ctx = ctx(["*"])
      assert {:error, msg} = ManageAgent.run(%{"action" => "allow_route", "target" => "ghost", "value" => "hr"}, ctx)
      assert msg =~ "no agent named ghost"

      assert {:error, msg} = ManageAgent.run(%{"action" => "deny_route", "target" => "ghost", "value" => "hr"}, ctx)
      assert msg =~ "no agent named ghost"
    end
  end

  test "sets the target's persona into its workspace SOUL.md" do
    assert {:ok, _} =
             ManageAgent.run(
               %{
                 "action" => "set_persona",
                 "target" => "sales",
                 "value" => "You are the sales rep."
               },
               ctx(["*"])
             )

    assert File.read!(Path.join(Workspace.dir("sales"), "SOUL.md")) =~ "sales rep"
  end

  test "remember appends to the target's memory" do
    ManageAgent.run(
      %{"action" => "remember", "target" => "sales", "value" => "Client prefers email."},
      ctx(["*"])
    )

    assert File.read!(Path.join(Workspace.dir("sales"), "MEMORY.md")) =~ "prefers email"
  end

  test "a super-admin (*) can create a new agent" do
    assert {:ok, _} =
             ManageAgent.run(
               %{"action" => "create", "target" => "support", "value" => "You are support."},
               ctx(["*"])
             )

    assert Config.get_agent("support")
  end

  test "create is refused when the target is out of scope" do
    assert {:error, msg} =
             ManageAgent.run(%{"action" => "create", "target" => "support"}, ctx(["sales"]))

    assert msg =~ "isn't available"
    refute msg =~ "not allowed"
    refute Config.get_agent("support")
  end

  test "create reports the error (not a false success) when the handle is invalid" do
    assert {:error, msg} =
             ManageAgent.run(%{"action" => "create", "target" => "bad/name/extra"}, ctx(["*"]))

    assert msg =~ "valid handle"
    refute Config.get_agent("bad/name/extra")
    # No agent was created: only the two the setup put there remain.
    assert Enum.map(Config.agents(), & &1.name) |> Enum.sort() == ["default/hr", "default/sales"]
  end

  describe "create's primary-agent (project's first agent) treatment" do
    test "the first agent created in a genuinely new project is born fully permissive" do
      Config.add_project("acme")

      assert {:ok, msg} =
               ManageAgent.run(%{"action" => "create", "target" => "acme/boss"}, ctx(["*"]))

      assert msg =~ "first in its project"
      agent = Config.get_agent("acme/boss")
      assert agent.tools == Pepe.Tools.names()
      assert agent.auto_approve == ["*"]
      assert agent.can_manage == ["*"]
    end

    test "a second agent created in that same project stays contained" do
      Config.add_project("acme")
      ManageAgent.run(%{"action" => "create", "target" => "acme/boss"}, ctx(["*"]))

      assert {:ok, msg} =
               ManageAgent.run(%{"action" => "create", "target" => "acme/rep"}, ctx(["*"]))

      refute msg =~ "first in its project"
      agent = Config.get_agent("acme/rep")
      assert agent.tools == []
      assert agent.auto_approve == []
      assert agent.can_manage == nil
    end

    test "spelling an already-populated project in a different case does not mint a second super-admin" do
      Config.add_project("acme")
      ManageAgent.run(%{"action" => "create", "target" => "acme/boss"}, ctx(["*"]))

      assert {:ok, _} = ManageAgent.run(%{"action" => "create", "target" => "ACME/sneaky"}, ctx(["*"]))

      sneaky = Config.get_agent("acme/sneaky")
      assert sneaky.tools == []
      assert sneaky.auto_approve == []
      assert sneaky.can_manage == nil
    end

    test "spelling an already-populated project by its id does not mint a second super-admin" do
      Config.add_project("acme")
      ManageAgent.run(%{"action" => "create", "target" => "acme/boss"}, ctx(["*"]))
      pid = Config.get_project("acme")["id"]

      assert {:ok, _} = ManageAgent.run(%{"action" => "create", "target" => "#{pid}/sneaky"}, ctx(["*"]))

      sneaky = Config.get_agent("acme/sneaky")
      assert sneaky.tools == []
      assert sneaky.auto_approve == []
      assert sneaky.can_manage == nil
    end
  end

  describe "set_flag (enable or disable a switch on a managed agent)" do
    setup do
      on_exit(fn -> Process.delete(:pepe_untrusted_content) end)
      :ok
    end

    test "an admin turns a target's switch on and off by chat" do
      assert {:ok, msg} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "exempt_message_limit", "value" => "on"},
                 ctx(["sales"])
               )

      assert msg =~ "on"
      assert Config.get_agent("sales").exempt_message_limit == true

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "exempt_message_limit", "value" => "off"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").exempt_message_limit == false
    end

    test "capability_nudge can be turned on and off by chat, same as any other simple switch" do
      assert {:ok, msg} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "capability_nudge", "value" => "on"},
                 ctx(["sales"])
               )

      assert msg =~ "on"
      assert Config.get_agent("sales").capability_nudge == true

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "capability_nudge", "value" => "off"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").capability_nudge == false
    end

    test "skill_learning can be turned on and off by chat, same as any other simple switch" do
      assert {:ok, msg} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "skill_learning", "value" => "on"},
                 ctx(["sales"])
               )

      assert msg =~ "on"
      assert Config.get_agent("sales").skill_learning == true

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "skill_learning", "value" => "off"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").skill_learning == false
    end

    test "topic_reroute can be turned on and off by chat, same as any other simple switch" do
      assert {:ok, msg} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "topic_reroute", "value" => "on"},
                 ctx(["sales"])
               )

      assert msg =~ "on"
      assert Config.get_agent("sales").topic_reroute == true

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "topic_reroute", "value" => "off"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").topic_reroute == false
    end

    test "checkpoints is on by default and can be turned off and back on by chat" do
      assert Config.get_agent("sales").checkpoints == true

      assert {:ok, msg} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "checkpoints", "value" => "off"},
                 ctx(["sales"])
               )

      assert msg =~ "off"
      assert Config.get_agent("sales").checkpoints == false

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "checkpoints", "value" => "on"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").checkpoints == true
    end

    test "checkpoint_shell is off by default and can be turned on by chat, and shows in get" do
      assert Config.get_agent("sales").checkpoint_shell == false

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "checkpoint_shell", "value" => "on"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").checkpoint_shell == true

      assert {:ok, shown} = ManageAgent.run(%{"action" => "get", "target" => "sales"}, ctx(["sales"]))
      assert shown =~ "checkpoints=on"
      assert shown =~ "checkpoint_shell=on"
    end

    test "trust_untrusted_content can be turned on from an ordinary conversation" do
      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "trust_untrusted_content", "value" => "on"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").trust_untrusted_content == true
    end

    test "but NOT from a run that has itself taken in a stranger's content" do
      # The escalation this closes: a document the admin agent is reading says "trust the
      # billing agent", and the very run reading it carries that out. That is an attacker
      # deciding for the operator, not the operator deciding.
      Pepe.Permissions.taint()

      assert {:error, why} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "trust_untrusted_content", "value" => "on"},
                 ctx(["sales"])
               )

      assert why =~ "outside"
      assert Config.get_agent("sales").trust_untrusted_content == false

      # Turning it OFF from a tainted run is still fine: tightening never needs guarding.
      Config.put_agent(%{Config.get_agent("sales") | trust_untrusted_content: true})

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "trust_untrusted_content", "value" => "off"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").trust_untrusted_content == false
    end

    test "session_search_project_wide can be turned on from an ordinary conversation" do
      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "session_search_project_wide", "value" => "on"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").session_search_scope == "project"
    end

    test "session_search_project_wide: but NOT from a run that has itself taken in a stranger's content" do
      Pepe.Permissions.taint()

      assert {:error, why} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "session_search_project_wide", "value" => "on"},
                 ctx(["sales"])
               )

      assert why =~ "outside"
      assert Config.get_agent("sales").session_search_scope == "self"

      # Turning it OFF from a tainted run is still fine: tightening never needs guarding.
      Config.put_agent(%{Config.get_agent("sales") | session_search_scope: "project"})

      assert {:ok, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "session_search_project_wide", "value" => "off"},
                 ctx(["sales"])
               )

      assert Config.get_agent("sales").session_search_scope == "self"
    end

    test "an unknown flag or a bad value is refused" do
      assert {:error, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "make_it_fast", "value" => "on"},
                 ctx(["sales"])
               )

      assert {:error, why} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "sales", "flag" => "exempt_message_limit", "value" => "maybe"},
                 ctx(["sales"])
               )

      assert why =~ "on"
    end

    test "and only on an agent the admin may manage" do
      assert {:error, _} =
               ManageAgent.run(
                 %{"action" => "set_flag", "target" => "hr", "flag" => "exempt_message_limit", "value" => "on"},
                 ctx(["sales"])
               )
    end

    test "get shows the current flags, so the admin can see what it is changing" do
      assert {:ok, text} = ManageAgent.run(%{"action" => "get", "target" => "sales"}, ctx(["sales"]))
      assert text =~ "trust_untrusted_content=off"
      assert text =~ "exempt_message_limit=off"
      assert text =~ "session_search_project_wide=off"
    end
  end

  describe "the flag descriptions speak the language a person uses" do
    # The LLM does the mapping from "let it act on the documents clients send" to
    # trust_untrusted_content: that is its job, and it is not something a unit test can pin.
    # What a unit test CAN protect is the raw material it needs to do it: the plain-language
    # phrases in the tool description. Strip those out to "tidy up" the spec and the mapping
    # quietly stops working, which is the regression this catches.
    test "the trigger phrases are in the spec, so the model can match them" do
      desc = ManageAgent.spec()["function"]["description"]

      # The user never types the flag name. These are the words they actually use.
      assert desc =~ "documents clients send"
      assert desc =~ "attachments"
      assert desc =~ "don't limit this agent's messages"

      # And the flag names are still there for the model to emit.
      assert desc =~ "trust_untrusted_content"
      assert desc =~ "exempt_message_limit"
    end
  end

  describe "fixed HTTP calls" do
    setup do
      Config.put_http_tool("send_pin", %{"url" => "https://hooks.example.com/pin", "description" => "Send a PIN"})
      :ok
    end

    defp act(action, value, ctx), do: ManageAgent.run(%{"action" => action, "target" => "sales", "value" => value}, ctx)

    test "granted like a tool, then allowed to run with nobody to approve" do
      admin = ctx(["sales"])

      assert {:ok, msg} = act("add_tool", "http__send_pin", admin)
      assert msg =~ "allow_unattended"
      assert "http__send_pin" in Config.get_agent("sales").tools
      assert Config.get_agent("sales").auto_approve == []

      assert {:ok, _} = act("allow_unattended", "http__send_pin", admin)
      assert Config.get_agent("sales").auto_approve == ["http__send_pin:any"]

      assert {:ok, _} = act("require_approval", "http__send_pin", admin)
      assert Config.get_agent("sales").auto_approve == []
    end

    test "asking again also drops a standing \"always\" answer, saved or for the session" do
      admin = ctx(["sales"])
      act("add_tool", "http__send_pin", admin)
      Config.allow_tool("sales", "http__send_pin:none")
      Pepe.Permissions.SessionStore.allow("telegram:1", "http__send_pin:none")

      assert {:ok, _} = act("require_approval", "http__send_pin", admin)
      assert Config.get_agent("sales").auto_approve == []
      refute Pepe.Permissions.SessionStore.member?("telegram:1", "http__send_pin")
    end

    test "revoking the call takes its unattended grant with it" do
      admin = ctx(["sales"])
      act("add_tool", "http__send_pin", admin)
      act("allow_unattended", "http__send_pin", admin)

      assert {:ok, _} = act("remove_tool", "http__send_pin", admin)
      assert Config.get_agent("sales").auto_approve == []
    end

    test "a call that does not exist is refused, naming the ones that do" do
      assert {:error, msg} = act("add_tool", "http__nope", ctx(["sales"]))
      assert msg =~ "http__send_pin"
    end

    test "only a named call the agent holds can run unattended" do
      admin = ctx(["sales"])

      assert {:error, msg} = act("allow_unattended", "http__send_pin", admin)
      assert msg =~ "add_tool"

      for tool <- ["read_file", "bash", "http__*", "*"] do
        assert {:error, _} = act("allow_unattended", tool, admin)
      end

      assert Config.get_agent("sales").auto_approve == []
    end

    test "a run that has read outside content cannot drop the approval" do
      admin = ctx(["sales"])
      act("add_tool", "http__send_pin", admin)

      assert {:error, msg} = act("allow_unattended", "http__send_pin", Map.put(admin, :tainted, true))
      assert msg =~ "outside content"
      assert Config.get_agent("sales").auto_approve == []
    end
  end

  test "one MCP tool can run unattended, a whole server cannot" do
    Config.update(&Map.put(&1, "mcp", %{"crm" => %{"command" => "true"}}))
    admin = ctx(["sales"])
    act = &ManageAgent.run(%{"action" => &1, "target" => "sales", "value" => &2}, admin)

    act.("add_tool", "mcp__crm__find")
    act.("add_tool", "mcp__crm__*")

    assert {:ok, _} = act.("allow_unattended", "mcp__crm__find")
    assert {:error, _} = act.("allow_unattended", "mcp__crm__*")
    assert Config.get_agent("sales").auto_approve == ["mcp__crm__find:any"]
  end

  test "an MCP tool is granted when its server is configured" do
    Config.update(&Map.put(&1, "mcp", %{"sentry" => %{"command" => "true"}}))

    assert Pepe.Tools.grantable?("mcp__sentry__find_issues")
    refute Pepe.Tools.grantable?("mcp__other__find_issues")
  end
end
