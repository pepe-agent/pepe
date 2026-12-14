defmodule Pepe.Permissions.SessionStore do
  @moduledoc """
  In-memory, per-VM store of session-scoped tool approvals (the `:session` grant).

  Backed by a public named ETS table owned by this process for the node's lifetime.
  Being in RAM only is the point: a `:session` grant is forgotten when the session
  is reset (`/new` -> `clear/1`) and when the node restarts - unlike an `:always`
  grant, which is persisted on the agent in `config.json`.
  """

  use GenServer

  @table :pepe_session_approvals

  def start_link(_opts), do: GenServer.start_link(__MODULE__, :ok, name: __MODULE__)

  @doc """
  Remember a grant for `session_key` for the rest of this session.

  `grant` is a `Pepe.Permissions.Grant` string (`"bash:deletes"`), not a bare tool name: a
  session grant remembers what it was given for, exactly as a persisted one does.
  """
  def allow(session_key, grant) do
    ensure_table()
    :ets.insert(@table, {{session_key, grant}})
    :ok
  end

  @doc "Every grant remembered for `session_key`."
  def grants(session_key) do
    ensure_table()
    :ets.select(@table, [{{{session_key, :"$1"}}, [], [:"$1"]}])
  end

  @doc "Whether `tool` is approved for `session_key`, whatever the risk (used by tests/tools)."
  def member?(session_key, tool) do
    ensure_table()
    Enum.any?(grants(session_key), &(Pepe.Permissions.Grant.parse(&1) |> elem(0) == tool))
  end

  @doc "Forget every grant for `session_key` (called on `/new`)."
  def clear(session_key) do
    ensure_table()
    :ets.match_delete(@table, {{session_key, :_}})
    :ok
  end

  @doc """
  Forget only the grants for `tool` under `session_key` - the per-tool undo of `allow/2`.
  Used when a persisted (`:always`) grant for that tool is revoked
  (`Pepe.Permissions.Grants.revoke/2`): `remember/4` writes the same grant into both places
  at once, so revoking only the persisted half would leave the in-memory copy silently
  covering the tool for the rest of that live session. `clear/1` is deliberately not reused
  here - it would also drop unrelated `:session` grants on other tools.
  """
  def disallow(session_key, tool) do
    ensure_table()

    session_key
    |> grants()
    |> Enum.filter(&(Pepe.Permissions.Grant.parse(&1) |> elem(0) == tool))
    |> Enum.each(&:ets.delete(@table, {session_key, &1}))

    :ok
  end

  @doc """
  Forget the grants for `tool` in every session. For taking an approval back from an agent: its
  sessions are not tracked by agent, and asking once more elsewhere is the harmless direction.
  """
  def disallow_everywhere(tool) do
    ensure_table()

    @table
    |> :ets.select([{{{:"$1", :"$2"}}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.filter(fn {_key, grant} -> Pepe.Permissions.Grant.parse(grant) |> elem(0) == tool end)
    |> Enum.each(&:ets.delete(@table, &1))

    :ok
  end

  @impl true
  def init(:ok) do
    ensure_table()
    {:ok, %{}}
  end

  # Create the table if it isn't there yet - tolerates being called before the
  # GenServer has started (e.g. from a fast CLI path).
  defp ensure_table do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [:set, :public, :named_table, read_concurrency: true])
    end

    :ok
  rescue
    ArgumentError -> :ok
  end
end
