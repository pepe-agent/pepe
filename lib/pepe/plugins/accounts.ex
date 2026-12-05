defmodule Pepe.Plugins.Accounts do
  @moduledoc """
  Named accounts of a plugin, and which agents may use them.

  A plugin has one account out of the box, `"default"`: the settings of its Configure form.
  An operator can add named ones next to it (a mailbox per area of a company, say). A plugin
  opts in by marking in its manifest what makes an account a different account:

      "config": [
        {"key": "client_id", "label": "OAuth client ID"},
        {"key": "refresh_token", "label": "Refresh token", "type": "secret", "per_account": true}
      ]

  A named account has its own value for every `per_account` field and **never** borrows it
  from the default one: a half-set account must fail, not act on somebody else's mailbox. The
  other fields (an OAuth client shared by all of them) fall back to the default's.

  ## Who may use which

  An agent with no entry for a plugin uses the default account only, which is what every
  agent did before named accounts existed. An entry (`Pepe.Config.Agent`'s
  `plugin_accounts`) is the complete list of what it may use: `"default"`, account names, or
  `"*"` for all of them. An empty list means none.
  """

  alias Pepe.Config
  alias Pepe.Plugins

  @default "default"
  @name ~r/\A[a-z0-9][a-z0-9_-]{0,39}\z/

  @doc "The name of the account made of the plugin's own settings."
  def default, do: @default

  @doc false
  # Left on an agent whose grants could not be read at all: it then has no account of any plugin.
  def unreadable, do: "!unreadable"

  @doc "Can this plugin have named accounts?"
  @spec supported?(String.t()) :: boolean()
  def supported?(plugin), do: own_fields(plugin) != []

  @doc "The fields each named account must have for itself."
  @spec own_fields(String.t()) :: [map()]
  def own_fields(plugin), do: plugin |> Plugins.config_schema() |> Enum.filter(&(&1["per_account"] == true))

  @doc "The plugin's named accounts, sorted. The default one is not listed."
  @spec list(String.t()) :: [String.t()]
  def list(plugin), do: plugin |> accounts() |> Map.keys() |> Enum.sort()

  @doc "The saved settings of a named account, as stored (references not interpolated)."
  @spec saved(String.t(), String.t()) :: map()
  def saved(plugin, account), do: Map.get(accounts(plugin), account, %{})

  defp accounts(plugin) do
    case Config.plugin_config(plugin)["accounts"] do
      accounts when is_map(accounts) -> Map.filter(accounts, fn {_name, settings} -> is_map(settings) end)
      _ -> %{}
    end
  end

  @doc """
  One setting of one account, interpolating `${ENV_VAR}` refs. `default` when unset, and for
  an account that does not exist.
  """
  @spec config(String.t(), String.t(), String.t(), term()) :: term()
  def config(plugin, account, key, default \\ nil)

  def config(plugin, @default, key, default), do: Plugins.config(plugin, key, default)

  def config(plugin, account, key, default) do
    case accounts(plugin)[account] do
      nil -> default
      settings -> own_or_shared(plugin, settings[key], key, default)
    end
  end

  defp own_or_shared(plugin, value, key, default) when value in [nil, ""] do
    if Enum.any?(own_fields(plugin), &(&1["key"] == key)), do: default, else: Plugins.config(plugin, key, default)
  end

  defp own_or_shared(_plugin, value, _key, _default), do: Config.interpolate(value)

  @doc """
  Create or change a named account. `changes` is merged into what it has, and an empty or
  `nil` value removes its key.
  """
  @spec put(String.t(), String.t(), map()) :: :ok | {:error, :invalid_name | :unsupported}
  def put(plugin, account, changes) when is_map(changes), do: write(plugin, account, changes, :upsert)

  @doc "Like `put/3`, but refuses a name that is already taken."
  @spec create(String.t(), String.t(), map()) :: :ok | {:error, :invalid_name | :unsupported | :already_exists}
  def create(plugin, account, changes) when is_map(changes), do: write(plugin, account, changes, :create)

  @doc "Like `put/3`, but refuses an account that does not exist (any more)."
  @spec change(String.t(), String.t(), map()) :: :ok | {:error, :invalid_name | :unsupported | :unknown_account}
  def change(plugin, account, changes) when is_map(changes), do: write(plugin, account, changes, :change)

  defp write(plugin, account, changes, mode) do
    cond do
      not valid_name?(account) -> {:error, :invalid_name}
      not supported?(plugin) -> {:error, :unsupported}
      true -> Config.put_plugin_account(plugin, account, changes, mode)
    end
  end

  @doc "Can `name` be given to a new account? Lowercase letters, digits, `-` and `_`; not `default`."
  @spec valid_name?(term()) :: boolean()
  def valid_name?(name), do: is_binary(name) and name != @default and name =~ @name

  @doc "Delete a named account, and take it off every agent that listed it."
  @spec delete(String.t(), String.t()) :: :ok | {:error, :unknown_account}
  def delete(plugin, account) do
    if account in list(plugin),
      do: Config.delete_plugin_account(plugin, account),
      else: {:error, :unknown_account}
  end

  @doc "Does `account` name something that can be granted: the default, `*`, or an existing account?"
  @spec grantable?(String.t(), String.t()) :: boolean()
  def grantable?(plugin, account), do: supported?(plugin) and (account in [@default, "*"] or account in list(plugin))

  @doc "The accounts of `plugin` that the agent of this turn may use, the default first."
  @spec allowed(String.t(), map()) :: [String.t()]
  def allowed(plugin, ctx), do: expand(plugin, granted(Map.get(ctx, :agent), plugin))

  @doc "What is listed on an agent for a plugin (`*` not expanded)."
  @spec granted(map() | nil, String.t()) :: [String.t()]
  def granted(%{plugin_accounts: grants}, plugin) when is_map(grants) do
    case Map.fetch(grants, plugin) do
      {:ok, list} when is_list(list) -> list
      {:ok, _unreadable} -> []
      :error -> if Map.has_key?(grants, unreadable()), do: [], else: [@default]
    end
  end

  def granted(_agent, _plugin), do: [@default]

  @doc """
  An agent's grants with one plugin's list replaced. "Only the default" is what no entry
  means, so it is not written down, except on an agent whose grants could not be read, where no
  entry means nothing.
  """
  @spec write_grant(map(), String.t(), [String.t()]) :: map()
  def write_grant(grants, plugin, [@default]) do
    if Map.has_key?(grants, unreadable()),
      do: Map.put(grants, plugin, [@default]),
      else: Map.delete(grants, plugin)
  end

  def write_grant(grants, plugin, list), do: Map.put(grants, plugin, list)

  defp expand(plugin, granted) do
    existing = [@default | list(plugin)]
    if "*" in granted, do: existing, else: Enum.filter(existing, &(&1 in granted))
  end

  @doc """
  The account a tool call should act on. `requested` is what the model asked for, or nothing:
  then the default one if the agent may use it, or the only one it has.
  """
  @spec resolve(String.t(), String.t() | nil, map()) :: {:ok, String.t()} | {:error, String.t()}
  def resolve(plugin, requested, ctx) do
    allowed = allowed(plugin, ctx)

    cond do
      allowed == [] -> {:error, "this agent may not use any #{plugin} account"}
      requested in [nil, ""] -> implied(allowed)
      requested in allowed -> {:ok, requested}
      # Only names what the agent has: the other accounts are none of its business.
      true -> {:error, "this agent has no #{plugin} account named #{inspect(requested)}; use one of: #{Enum.join(allowed, ", ")}"}
    end
  end

  defp implied([@default | _]), do: {:ok, @default}
  defp implied([only]), do: {:ok, only}
  defp implied(several), do: {:error, "say which 'account' to use, one of: #{Enum.join(several, ", ")}"}

  @doc """
  The `"account"` property to add to a tool's parameters for this turn, or `nil` when there is
  nothing to choose (the agent has at most one account).
  """
  @spec parameter(String.t(), map()) :: map() | nil
  def parameter(plugin, ctx) do
    case allowed(plugin, ctx) do
      [_, _ | _] = several ->
        omitted = if @default in several, do: " Leave it out for the default one.", else: ""
        %{"type" => "string", "enum" => several, "description" => "Which account to act on." <> omitted}

      _ ->
        nil
    end
  end
end
