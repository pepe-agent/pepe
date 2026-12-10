defmodule Pepe.CronScriptTest do
  @moduledoc """
  A cron of kind "script" runs a shell command on a schedule with no model call. What it
  prints decides the rest: nothing means nothing happens, something is delivered as it is, or,
  with `wake`, is handed to the agent as quoted data.
  """
  use ExUnit.Case, async: false

  alias Pepe.Config
  alias Pepe.Config.Agent
  alias Pepe.Config.Cron
  alias Pepe.Config.Model
  alias Pepe.Cron.Log

  setup do
    {:ok, _} = Application.ensure_all_started(:req)
    {:ok, server} = Bandit.start_link(plug: Pepe.Test.MockLLM, port: 0, scheme: :http)
    {:ok, {_addr, port}} = ThousandIsland.listener_info(server)
    on_exit(fn -> Process.exit(server, :normal) end)

    home = Path.join(System.tmp_dir!(), "pepe_cron_script_#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    prev = System.get_env("PEPE_HOME")
    System.put_env("PEPE_HOME", home)

    on_exit(fn ->
      if prev, do: System.put_env("PEPE_HOME", prev), else: System.delete_env("PEPE_HOME")
      File.rm_rf(home)
    end)

    Config.put_model(%Model{name: "mock", base_url: "http://localhost:#{port}", api_key: "test", model: "mock-model"})
    Config.put_agent(%Agent{name: "assistant", system_prompt: "x", tools: ["bash"], model: "mock"})

    # A model nobody listens on: a run that reaches it fails, so a passing run never did.
    Config.put_model(%Model{name: "dead", base_url: "http://localhost:1", api_key: "test", model: "dead-model"})
    Config.put_agent(%Agent{name: "silent", system_prompt: "x", tools: ["bash"], model: "dead"})

    :ok
  end

  defp script(command, overrides \\ %{}) do
    struct(
      %Cron{
        id: "check",
        name: "Check",
        agent: "assistant",
        kind: "script",
        command: command,
        schedule: "*/10 * * * *",
        timezone: "Etc/UTC",
        deliver: "none"
      },
      overrides
    )
  end

  test "a script that prints nothing does nothing: no history line, no model, only the time it looked" do
    cron = script("true", %{agent: "silent", wake: true, prompt: "judge it"})
    Config.put_cron(cron)

    assert {:ok, ""} = Pepe.Cron.run(cron, :scheduler)
    assert Log.tail("check") == []

    saved = Config.get_cron("check")
    assert saved.last_run
    assert saved.last_result == "(nothing to report)"
  end

  test "a script that prints something has it delivered as it is, and the model is not involved" do
    cron = script("echo 'two conversations are due'", %{agent: "silent"})
    Config.put_cron(cron)

    assert {:ok, "two conversations are due"} = Pepe.Cron.run(cron, :scheduler)
    assert [%{"ok" => true, "output" => "two conversations are due"} = entry] = Log.tail("check")
    refute entry["woke"]
  end

  test "with wake, what the script printed reaches the agent as quoted data, and the history says so" do
    cron = script("echo TRIGGER_SPEAK", %{wake: true, prompt: "Decide what to do."})
    Config.put_cron(cron)

    assert {:ok, "Something happened!"} = Pepe.Cron.run(cron, :scheduler)
    assert [%{"ok" => true, "woke" => true}] = Log.tail("check")
  end

  test "wake_agent: the script runs as one agent and another, with no shell, is the one woken" do
    # "silent" has the shell but a dead model, "assistant" a working model: if the run reaches
    # the model it was the woken agent's, not the script owner's.
    Config.put_agent(%Agent{name: "talker", system_prompt: "x", tools: [], model: "mock"})

    cron = script("echo TRIGGER_SPEAK", %{agent: "silent", wake: true, wake_agent: "talker", prompt: "Decide."})
    Config.put_cron(cron)

    assert {:ok, "Something happened!"} = Pepe.Cron.run(cron, :scheduler)
    assert Config.get_cron("check").wake_agent == "talker"
  end

  describe "then: the step after the agent answered" do
    test "it gets what the check printed and the agent's reply, and acts on them" do
      out = Path.join(System.tmp_dir!(), "pepe_then_#{System.unique_integer([:positive])}.txt")
      on_exit(fn -> File.rm(out) end)

      # The destination (conv-42) comes from the check, never from the reply.
      cron =
        script("echo conv-42; echo TRIGGER_SPEAK", %{
          wake: true,
          prompt: "Decide.",
          then: "cat > #{out}"
        })

      Config.put_cron(cron)

      # The step printed nothing (it sent by itself), so there is nothing left to deliver.
      assert {:ok, "Something happened!"} = Pepe.Cron.run(cron, :scheduler)

      assert %{"printed" => printed, "reply" => "Something happened!"} = out |> File.read!() |> Jason.decode!()
      assert printed =~ "conv-42"
      assert [%{"ok" => true, "woke" => true, "output" => "Something happened!"}] = Log.tail("check")
    end

    test "what the step prints is the result that gets delivered" do
      cron = script("echo TRIGGER_SPEAK", %{wake: true, prompt: "Decide.", then: "echo sent to conv-42"})
      Config.put_cron(cron)

      assert {:ok, "sent to conv-42"} = Pepe.Cron.run(cron, :scheduler)
    end

    test "the input is also a file named by PEPE_CRON_INPUT, and it is removed afterwards" do
      cron = script("echo TRIGGER_SPEAK", %{wake: true, prompt: "Decide.", then: "echo $PEPE_CRON_INPUT"})
      Config.put_cron(cron)

      assert {:ok, path} = Pepe.Cron.run(cron, :scheduler)
      assert path =~ "pepe_cron_"
      refute File.exists?(path)
    end

    test "a failing step is a failed run" do
      cron = script("echo TRIGGER_SPEAK", %{wake: true, prompt: "Decide.", then: "echo no >&2; exit 4"})
      Config.put_cron(cron)

      assert {:error, {:script_exit, 4, _}} = Pepe.Cron.run(cron, :scheduler)
      assert [%{"ok" => false}] = Log.tail("check")
    end

    test "it never runs when the check printed nothing, so the agent is never woken either" do
      marker = Path.join(System.tmp_dir!(), "pepe_then_ran_#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm(marker) end)
      cron = script("true", %{wake: true, prompt: "Decide.", then: "touch #{marker}"})
      Config.put_cron(cron)

      assert {:ok, ""} = Pepe.Cron.run(cron, :scheduler)
      refute File.exists?(marker)
    end

    test "the same refusals as any shell apply to it" do
      cron = script("echo TRIGGER_SPEAK", %{wake: true, prompt: "Decide.", then: "rm -rf /"})
      Config.put_cron(cron)

      assert {:error, {:refused, _}} = Pepe.Cron.run(cron, :scheduler)
    end
  end

  test "a failing script is a failed run, with its output kept, and nothing is delivered" do
    cron = script("echo broke; exit 3")
    Config.put_cron(cron)

    assert {:error, {:script_exit, 3, "broke\n"}} = Pepe.Cron.run(cron, :scheduler)
    assert [%{"ok" => false}] = Log.tail("check")
  end

  test "the same refusals as the agent's shell tool apply" do
    cron = script("rm -rf /")
    Config.put_cron(cron)

    assert {:error, {:refused, _why}} = Pepe.Cron.run(cron, :scheduler)
  end

  test "the script runs in the agent's workspace" do
    dir = Pepe.Agent.Workspace.dir("assistant")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "due.txt"), "alice")
    cron = script("cat due.txt")
    Config.put_cron(cron)

    assert {:ok, "alice"} = Pepe.Cron.run(cron, :scheduler)
  end

  test "a cron saved before scripts existed still reads as an ordinary prompt task" do
    Config.put_cron(%Cron{id: "old", name: "Old", agent: "assistant", prompt: "hi", schedule: "0 8 * * *"})

    old = Config.get_cron("old")
    assert old.kind == "prompt"
    assert old.command == nil
    refute old.wake
  end

  describe "runs_per_day/1 and frequent_ai?/1" do
    test "counts the runs in a day" do
      assert Pepe.Cron.runs_per_day("*/10 * * * *") in 143..145
      assert Pepe.Cron.runs_per_day("0 8 * * *") == 1
      assert Pepe.Cron.runs_per_day("not a schedule") == 0
    end

    test "only a prompt task that fires more than hourly counts" do
      assert Pepe.Cron.frequent_ai?(%Cron{kind: "prompt", schedule: "*/10 * * * *"})
      refute Pepe.Cron.frequent_ai?(%Cron{kind: "prompt", schedule: "0 * * * *"})
      refute Pepe.Cron.frequent_ai?(%Cron{kind: "script", schedule: "*/10 * * * *"})
    end
  end
end
