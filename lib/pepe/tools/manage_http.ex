defmodule Pepe.Tools.ManageHttp do
  @moduledoc """
  Let an agent set up **fixed HTTP tools** from a conversation: one named call to one address,
  which another agent can then use without ever seeing the address or the credential.
  See `Pepe.HttpTools` for what that means and why it is safe to give to an agent with no shell.

  The typical flow:

    1. `add` a connection: its `url`, `method`, a `description` the other agent will read to
       decide when to use it, the `params` it may fill in, and any `headers` (a token goes in
       as a `${ENV_VAR}` reference, never raw).
    2. Grant an agent `http__<name>` with `manage_agent` (`add_tool`), and the same name in its
       `auto_approve` if it has to run unattended.

  It is a risky tool: it can point Pepe at an address and attach a credential to it, so it is
  in the allowlist and goes through the permission gate like `manage_mcp`. A token pasted in
  raw is saved and reported, not refused, for the same reason as there: it has already been
  typed into a chat. See `Pepe.Secrets`.
  """

  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]

  alias Pepe.Config
  alias Pepe.HttpTools

  @impl true
  def name, do: "manage_http"

  @impl true
  def spec do
    function(
      "manage_http",
      """
      Set up fixed HTTP tools: a named call to one address that another agent can use \
      without seeing the address or the token. Never put a token raw. A header value may be \
      ${ENV_VAR}, or a vault reference that is the whole value: \
      "exec:op read 'op://Vault/item/field'" (1Password, or any command that prints the \
      secret) or "file:/path". So a key that lives in a vault needs no environment variable \
      and no change to the server: point the header at it. The command only sees the \
      variables in secrets.vault_env (e.g. OP_SERVICE_ACCOUNT_TOKEN; config_set secrets.vault_env adds one). The stored value must \
      be the full header, such as "Basic abc..."; to build it from a username and password, \
      compose it inside the command. Actions:
      - add: needs `name` (lowercase, like send_pin), `url`, `description` (what the agent \
        reading it should know to decide when to call it). Optional: `method` (GET, POST, \
        PUT, PATCH or DELETE, default POST), `headers` (e.g. {"Authorization": "Bearer \
        ${N8N_TOKEN}"}), `params` (the only fields the agent may send: an object of \
        name -> {type: string|integer|number|boolean, description, required}), \
        `untrusted` (true when the answer carries text strangers wrote), `timeout_ms`.
      - list: show the configured connections (never their headers).
      - remove: delete one - needs `name`.

      An agent reaches a connection as http__<name> (or http__* for all). After adding, \
      grant it with manage_agent add_tool, and if the agent answers people with nobody to \
      approve each call, also manage_agent allow_unattended with the same http__<name>.
      """,
      %{
        "type" => "object",
        "properties" => %{
          "action" => %{"type" => "string", "enum" => ~w(add list remove)},
          "name" => %{"type" => "string", "description" => "The connection name, e.g. send_pin."},
          "url" => %{"type" => "string", "description" => "The address to call."},
          "description" => %{"type" => "string", "description" => "What it does and when to use it."},
          "method" => %{"type" => "string", "enum" => ~w(GET POST PUT PATCH DELETE)},
          "headers" => %{"type" => "object", "description" => "Request headers (values may be ${ENV_VAR}, exec:<command> or file:<path>)."},
          "params" => %{"type" => "object", "description" => "The fields the agent may send."},
          "untrusted" => %{"type" => "boolean"},
          "timeout_ms" => %{"type" => "integer"}
        },
        "required" => ["action"]
      }
    )
  end

  @impl true
  def run(%{"action" => action} = args, ctx) do
    if ctx[:agent], do: dispatch(action, args), else: {:error, "no calling agent in context"}
  end

  def run(_args, _ctx), do: {:error, "manage_http needs an `action`"}

  defp dispatch("list", _args), do: {:ok, render_list()}
  defp dispatch("add", args), do: add(args)
  defp dispatch("remove", %{"name" => name}), do: remove(name)
  defp dispatch(other, _args), do: {:error, "unknown or incomplete action: #{other}"}

  @fields ~w(url description method headers params untrusted timeout_ms)

  defp add(args) do
    name = args["name"]
    definition = args |> Map.take(@fields) |> Enum.reject(fn {_k, v} -> is_nil(v) end) |> Map.new()

    with :ok <- HttpTools.validate(name, definition) do
      Config.put_http_tool(name, definition)

      saved =
        "HTTP tool #{name} saved. Grant an agent http__#{name} with manage_agent add_tool, " <>
          "and use allow_unattended for it if that agent has nobody to approve each call."

      secrets = Pepe.Secrets.plaintext_in(definition["headers"] || %{})
      {:ok, saved <> Pepe.Secrets.warning(secrets, "the HTTP tool #{name}") <> HttpTools.credential_warning(definition)}
    end
  end

  defp remove(name) do
    case Config.http_tools()[name] do
      nil ->
        {:error, "no HTTP tool named #{name}"}

      _ ->
        Config.delete_http_tool(name)
        {:ok, "HTTP tool #{name} removed."}
    end
  end

  defp render_list do
    case Config.http_tools() do
      m when map_size(m) == 0 -> "No HTTP tools configured."
      tools -> tools |> Enum.sort() |> Enum.map_join("\n", &line/1)
    end
  end

  defp line({name, cfg}) do
    params = cfg["params"] |> Kernel.||(%{}) |> Map.keys() |> Enum.sort() |> Enum.join(", ")
    auth = if map_size(cfg["headers"] || %{}) > 0, do: "with headers", else: "no headers"
    "• http__#{name}: #{cfg["method"] || "POST"} #{host(cfg["url"])} (#{auth}; params: #{if params == "", do: "none", else: params})"
  end

  # Only the host, never the path or a query: a webhook path is often itself the secret.
  defp host(url) do
    case URI.parse(to_string(url)) do
      %URI{host: host} when is_binary(host) -> host
      _ -> "?"
    end
  end
end
