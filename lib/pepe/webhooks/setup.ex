defmodule Pepe.Webhooks.Setup do
  @moduledoc """
  A channel connection built from what its provider declares in `config_schema/0`, so a
  channel that arrives as a plugin can be set up without writing any command of its own.

  Besides what the dashboard reads (`"key"`, `"label"`, `"type"`, `"hint"`), a field may say:

    * `"required"` - `true` when a connection cannot be created without it.
    * `"default"` - used when the field is not given. `{slug}` and `{SLUG}` stand for the
      connection's name, so a secret can default to an environment variable of its own
      (`"${WA_TOKEN_{SLUG}}"`).
  """

  alias Pepe.Webhooks

  @doc "A field's name as a command line flag, without the leading dashes."
  @spec flag(map()) :: String.t()
  def flag(%{"key" => key}), do: String.replace(key, "_", "-")

  @doc """
  The connection entry for `provider`, from the options common to every channel and the
  provider's own `fields` (a `%{key => value}` map). `{:error, {:missing, field}}` when a
  required field was neither given nor has a default.
  """
  @spec build(String.t(), String.t(), keyword(), map()) :: {:ok, map()} | {:error, {:missing, map()}}
  def build(provider, slug, opts, fields) do
    schema = Webhooks.provider(provider).config_schema()

    with {:ok, config} <- config(schema, slug, fields) do
      mode = if opts[:mode] == "admin", do: "admin", else: "support"
      support? = mode == "support"

      # Support, the default, is for strangers: it never learns and keeps no history.
      {:ok,
       compact(%{
         "provider" => provider,
         "project" => present(opts[:project]),
         "agent" => opts[:agent],
         "mode" => mode,
         "commands" => Keyword.get(opts, :commands, not support?),
         "trainers" => Webhooks.parse_trainers(opts[:trainers]) || if(support?, do: []),
         "approvers" => Webhooks.parse_trainers(opts[:approvers]),
         "ephemeral" => Keyword.get(opts, :ephemeral, support?),
         "agent_switch_locked" => Keyword.get(opts, :agent_switch_locked, false),
         "session_ttl_min" => opts[:ttl_min],
         "config" => config
       })}
    end
  end

  defp config(schema, slug, fields) do
    Enum.reduce_while(schema, {:ok, %{}}, fn field, {:ok, config} ->
      value = present(fields[field["key"]]) || default(field["default"], slug)

      cond do
        value -> {:cont, {:ok, Map.put(config, field["key"], value)}}
        field["required"] == true -> {:halt, {:error, {:missing, field}}}
        true -> {:cont, {:ok, config}}
      end
    end)
  end

  defp default(template, slug) when is_binary(template),
    do: template |> String.replace("{slug}", slug) |> String.replace("{SLUG}", env_name(slug))

  defp default(_template, _slug), do: nil

  defp env_name(slug), do: slug |> String.upcase() |> String.replace(~r/[^A-Z0-9_]/, "_")

  defp present(value) when is_binary(value), do: if(String.trim(value) != "", do: value)
  defp present(value), do: value

  defp compact(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)
end
