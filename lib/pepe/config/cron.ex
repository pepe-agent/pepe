defmodule Pepe.Config.Cron do
  @moduledoc """
  A scheduled task ("cron"): run an agent with a **self-contained** prompt on a
  recurring schedule, and deliver the result somewhere.

  Because a cron fires in a **fresh session** (no memory of any chat), its `prompt`
  must include everything the agent needs - the domain context, what to check, the
  window, the timezone. The agent bakes that in when it creates the job.
  """

  @derive Jason.Encoder
  defstruct id: nil,
            name: nil,
            agent: nil,
            prompt: nil,
            # "prompt" (run the agent on `prompt`), "consolidate" (a memory-housekeeping pass
            # over the agent's standing memory, ignoring `prompt`), "flow" (replay a
            # Pepe.Flow promoted for this agent, named in `flow` below, calling no model at
            # all - ignoring `prompt` the same way "consolidate" does), or "graph" (run a
            # Pepe.Graph definition for this agent, named in `graph` below), or "script" (run
            # the shell `command` below, no model call; see `wake`).
            kind: "prompt",
            # Only meaningful when kind == "flow": the Pepe.Flow's name (looked up under
            # this cron's own `agent`).
            flow: nil,
            # Only meaningful when kind == "graph": the Pepe.Graph definition's name
            # (looked up under this cron's own `agent`). A graph that pauses on a `human`
            # node stays `waiting_human` until someone runs `mix pepe graph resume` - the
            # cron firing again on its next schedule slot starts a brand new run, it does
            # not resume the paused one.
            graph: nil,
            # Only meaningful when kind == "script": the shell command, run in the agent's
            # workspace through the same sandbox as its `bash` tool. What it prints decides
            # what happens: nothing printed means nothing to do (no delivery, no model, no
            # history line); something printed is either delivered as it is, or, with `wake`,
            # handed to the agent together with `prompt`. A non-zero exit is a failed run.
            command: nil,
            # Only meaningful when kind == "script": when the command printed something, run
            # the agent on `prompt` plus that output instead of delivering the output as is.
            # This is the cheap-check, expensive-judgment split: the model is only paid for
            # when the script found something worth judging.
            wake: false,
            # Only with `wake`: the agent that is woken, when it is not the one that runs the
            # script. The script needs a shell, the one deciding what to say may need none
            # (a customer-facing agent), so they can be two different agents. nil = `agent`.
            wake_agent: nil,
            # Only with `wake`: a second shell command that runs AFTER the woken agent answered,
            # as the task's own agent (the one with the shell). It gets the check script's output
            # and the agent's reply as JSON on stdin and in the file named by PEPE_CRON_INPUT, so
            # the code that finally acts (re-check, send, never send twice) is code, not the
            # model: the destination comes from what the script selected, not from the reply.
            then: nil,
            # standard cron expression, e.g. "0 8 * * *"
            schedule: nil,
            timezone: "Etc/UTC",
            # optional model connection override; nil = the agent's model
            model: nil,
            # where to send the result: "telegram:<chat_id>" | "log"
            deliver: "log",
            enabled: true,
            # Run this job again even when the previous run of it is still going. False, and
            # deliberately: a cron here is an agent turn, not an idempotent script. It costs a
            # model call, it has side effects, and every run of it shares one agent workspace,
            # so a job that outgrows its own schedule would pile up, be billed twice, deliver
            # twice, and have two runs writing over each other. It is skipped instead, and the
            # skip is recorded, which is how you find out the job is too slow for its schedule.
            # Set this only where concurrency is genuinely what you want.
            overlap: false,
            last_run: nil,
            last_result: nil

  @type t :: %__MODULE__{}

  @spec from_map(map()) :: t()
  def from_map(map) when is_map(map) do
    %__MODULE__{
      id: map["id"],
      name: map["name"],
      agent: map["agent"],
      prompt: map["prompt"],
      kind: map["kind"] || "prompt",
      flow: map["flow"],
      graph: map["graph"],
      command: map["command"],
      wake: Map.get(map, "wake", false),
      wake_agent: map["wake_agent"],
      then: map["then"],
      schedule: map["schedule"],
      timezone: map["timezone"] || "Etc/UTC",
      model: map["model"],
      deliver: map["deliver"] || "log",
      enabled: Map.get(map, "enabled", true),
      overlap: Map.get(map, "overlap", false),
      last_run: map["last_run"],
      last_result: map["last_result"]
    }
  end
end
