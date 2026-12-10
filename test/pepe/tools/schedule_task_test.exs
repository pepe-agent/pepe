defmodule Pepe.Tools.ScheduleTaskTest do
  use ExUnit.Case, async: false

  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Tools.ScheduleTask

  setup do
    home = Path.join(System.tmp_dir!(), "pepe_sched_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    :ok
  end

  defp ctx(session_key \\ nil) do
    %{agent: %Agent{name: "zak"}, session_key: session_key}
  end

  test "creates a task, defaulting delivery to the originating chat" do
    assert {:ok, out} =
             ScheduleTask.run(
               %{
                 "action" => "create",
                 "name" => "Daily XML",
                 "prompt" => "Check the XML load.",
                 "schedule" => "0 8 * * *",
                 "timezone" => "America/Sao_Paulo"
               },
               ctx("telegram:123")
             )

    assert out =~ "created"

    [cron] = Config.crons()
    assert cron.name == "Daily XML"
    assert cron.agent == "zak"
    assert cron.timezone == "America/Sao_Paulo"
    # No explicit deliver -> reports back to the chat it was created in.
    assert cron.deliver == "telegram:123"
  end

  test "an empty deliver string falls back to the originating chat (not nowhere)" do
    assert {:ok, _} =
             ScheduleTask.run(
               %{
                 "action" => "create",
                 "name" => "Reminder",
                 "prompt" => "ping",
                 "schedule" => "30 23 * * *",
                 "deliver" => ""
               },
               ctx("telegram:842064390")
             )

    [cron] = Config.crons()
    # `deliver: ""` used to survive `"" || default` and deliver nowhere.
    assert cron.deliver == "telegram:842064390"
  end

  test "rejects an invalid schedule" do
    assert {:error, msg} =
             ScheduleTask.run(
               %{"action" => "create", "name" => "x", "prompt" => "y", "schedule" => "nope"},
               ctx()
             )

    assert msg =~ "invalid cron expression"
    assert Config.crons() == []
  end

  test "list, disable and remove operate on stored tasks" do
    ScheduleTask.run(
      %{
        "action" => "create",
        "name" => "Job A",
        "prompt" => "p",
        "schedule" => "0 8 * * *",
        "deliver" => "none"
      },
      ctx()
    )

    assert {:ok, listing} = ScheduleTask.run(%{"action" => "list"}, ctx())
    assert listing =~ "Job A"

    id = hd(Config.crons()).id
    assert {:ok, _} = ScheduleTask.run(%{"action" => "disable", "id" => id}, ctx())
    refute Config.get_cron(id).enabled

    assert {:ok, _} = ScheduleTask.run(%{"action" => "remove", "id" => id}, ctx())
    assert Config.crons() == []
  end

  describe "scripts and the cost of the AI" do
    defp base(extra) do
      Map.merge(%{"action" => "create", "name" => "Follow-ups", "schedule" => "*/10 * * * *"}, extra)
    end

    defp shell_ctx, do: %{agent: %Agent{name: "zak", tools: ["bash"]}, session_key: nil}

    test "a prompt task that calls the AI every few minutes is refused, with the number" do
      assert {:error, msg} = ScheduleTask.run(base(%{"prompt" => "check"}), ctx())
      assert msg =~ "times a day"
      assert msg =~ "wake"
      assert Config.crons() == []
    end

    test "it goes through once the person has agreed to the cost" do
      assert {:ok, out} = ScheduleTask.run(base(%{"prompt" => "check", "confirm_cost" => true}), ctx())
      assert out =~ "an AI call on every run"
      assert [%{kind: "prompt"}] = Config.crons()
    end

    test "an hourly or slower task never asks" do
      assert {:ok, _} = ScheduleTask.run(base(%{"prompt" => "check", "schedule" => "0 * * * *"}), ctx())
    end

    test "wake_agent wakes another agent, but only one the caller may message" do
      Config.put_agent(%Agent{name: "talker", tools: []})
      ctx = %{agent: %Agent{name: "zak", tools: ["bash"], can_message: ["talker"]}, session_key: nil}
      args = base(%{"command" => "./due.sh", "wake" => true, "prompt" => "decide", "wake_agent" => "talker"})

      assert {:ok, _} = ScheduleTask.run(args, ctx)
      assert [%{wake_agent: "talker"}] = Config.crons()

      stranger = %{ctx | agent: %Agent{name: "zak", tools: ["bash"], can_message: []}}
      assert {:error, msg} = ScheduleTask.run(%{args | "name" => "Other"}, stranger)
      assert msg =~ "isn't available"
      assert [_only_the_first] = Config.crons()
    end

    test "the tool tells the agent about waking another agent and answering in a conversation" do
      %{"function" => %{"description" => desc, "parameters" => params}} = ScheduleTask.spec()

      assert desc =~ "wake_agent"
      assert desc =~ "conversation:<session key>"
      assert Map.has_key?(params["properties"], "wake_agent")
      assert params["properties"]["deliver"]["description"] =~ "conversation:"
    end

    test "asked from a conversation on a channel, the answer goes back into that conversation by default" do
      ctx = %{agent: %Agent{name: "zak", tools: ["bash"]}, session_key: "slack:support:C123"}

      assert {:ok, _} = ScheduleTask.run(base(%{"command" => "./due.sh"}), ctx)
      assert [%{deliver: "conversation:slack:support:C123"}] = Config.crons()
    end

    test "asked from a chat that cannot be answered into later, it reports nowhere" do
      ctx = %{agent: %Agent{name: "zak", tools: ["bash"]}, session_key: "web:abc"}

      assert {:ok, _} = ScheduleTask.run(base(%{"command" => "./due.sh"}), ctx)
      assert [%{deliver: "none"}] = Config.crons()
    end

    test "then is kept with wake, refused without it, and described to the agent" do
      args = base(%{"command" => "./due.sh", "wake" => true, "prompt" => "decide", "then" => "./send.sh"})
      assert {:ok, _} = ScheduleTask.run(args, shell_ctx())
      assert [%{then: "./send.sh"}] = Config.crons()

      assert {:error, msg} = ScheduleTask.run(base(%{"name" => "B", "command" => "./due.sh", "then" => "./send.sh"}), shell_ctx())
      assert msg =~ "wake"

      %{"function" => %{"description" => desc}} = ScheduleTask.spec()
      assert desc =~ "`then`"
      assert desc =~ "PEPE_CRON_INPUT"
    end

    test "wake_agent without wake is refused" do
      args = base(%{"command" => "./due.sh", "wake_agent" => "talker"})
      assert {:error, msg} = ScheduleTask.run(args, shell_ctx())
      assert msg =~ "wake"
    end

    test "a script needs no confirmation, spends nothing, and needs no prompt unless it wakes the agent" do
      assert {:ok, out} =
               ScheduleTask.run(base(%{"command" => "./due.sh"}), shell_ctx())

      assert out =~ "no AI"
      assert [%{kind: "script", command: "./due.sh", wake: false}] = Config.crons()
    end

    test "a script that wakes the agent has to say what to do with what it printed" do
      assert {:error, msg} = ScheduleTask.run(base(%{"command" => "./due.sh", "wake" => true}), shell_ctx())
      assert msg =~ "prompt"

      assert {:ok, out} =
               ScheduleTask.run(
                 base(%{"command" => "./due.sh", "wake" => true, "prompt" => "Decide."}),
                 shell_ctx()
               )

      assert out =~ "no AI until the script prints something"
      assert [%{wake: true, prompt: "Decide."}] = Config.crons()
    end

    test "an agent without a shell tool cannot get one by scheduling a script" do
      assert {:error, msg} = ScheduleTask.run(base(%{"command" => "./due.sh"}), ctx())
      assert msg =~ "no shell tool"
      assert Config.crons() == []
    end

    test "the same refusals as the shell tool apply at creation" do
      assert {:error, msg} = ScheduleTask.run(base(%{"command" => "rm -rf /"}), shell_ctx())
      assert msg =~ "refused"
    end
  end
end
