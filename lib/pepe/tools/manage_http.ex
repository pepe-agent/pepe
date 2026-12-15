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
  alias Pepe.HttpTools.Credential

  @impl true
  def name, do: "manage_http"

  @impl true
  def spec do
    function(
      "manage_http",
      """
      Set up fixed HTTP tools: a named call to one address that another agent can use \
      without seeing the address or the token. Never put a token raw.

      How a call signs in: create a credential once (add_credential) and give its name in \
      `credential`. Pepe builds the header, so there is no base64 to do and no script to \
      write. Types: "basic" (username, password), "bearer" (token), "header" (header: the \
      header's name, such as X-API-Key, and value). Any field, and any header value, may be \
      ${ENV_VAR}, or a vault reference that is the whole value: \
      "exec:op read 'op://Vault/item/field'" (1Password, or any command that prints the \
      secret) or "file:/path". A vault command only sees the variables in secrets.vault_env \
      (e.g. OP_SERVICE_ACCOUNT_TOKEN; config_set secrets.vault_env adds one).

      Actions:
      - add_credential: needs `name`, `type` and that type's fields. Saving the same name \
        again replaces it, and every call using it follows.
      - remove_credential: needs `name`; refused while a call uses it.
      - add: needs `name` (lowercase, like send_pin), `url`, `description` (what the agent \
        reading it should know to decide when to call it). Optional: `method` (GET, POST, \
        PUT, PATCH or DELETE, default POST), `credential`, `headers` (anything else the API \
        wants), `params` (the only fields the agent may send: an object of \
        name -> {type: string|integer|number|boolean, description, required}), \
        `untrusted` (true when the answer carries text strangers wrote), `timeout_ms`.
      - update: needs `name`; changes only the fields you give and keeps the rest (no need \
        to resend the url). `headers` are added to the current ones, `remove_headers` (a \
        list of names) drops some, `credential` "" signs the call out, `params` replaces the \
        whole set. Use it to switch a call to a credential.
      - list: show the configured connections and credentials (never their values).
      - remove: delete one connection - needs `name`.

      An agent reaches a connection as http__<name> (or http__* for all). After adding, \
      grant it with manage_agent add_tool, and if the agent answers people with nobody to \
      approve each call, also manage_agent allow_unattended with the same http__<name>.
      """,
      %{
        "type" => "object",
        "properties" => %{
          "action" => %{"type" => "string", "enum" => ~w(add update list remove add_credential remove_credential)},
          "credential" => %{"type" => "string", "description" => "For add: the name of the credential the call signs in with."},
          "type" => %{"type" => "string", "enum" => Credential.types(), "description" => "For add_credential."},
          "username" => %{"type" => "string"},
          "password" => %{"type" => "string", "description" => "A ${ENV_VAR} or vault reference."},
          "token" => %{"type" => "string", "description" => "A ${ENV_VAR} or vault reference."},
          "header" => %{"type" => "string", "description" => "The header's name, for type header."},
          "value" => %{"type" => "string", "description" => "The header's value, for type header."},
          "name" => %{"type" => "string", "description" => "The connection name, e.g. send_pin."},
          "url" => %{"type" => "string", "description" => "The address to call."},
          "description" => %{"type" => "string", "description" => "What it does and when to use it."},
          "method" => %{"type" => "string", "enum" => ~w(GET POST PUT PATCH DELETE)},
          "headers" => %{"type" => "object", "description" => "Request headers (values may be ${ENV_VAR}, exec:<command> or file:<path>)."},
          "remove_headers" => %{"type" => "array", "items" => %{"type" => "string"}, "description" => "For update: header names to drop."},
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
  defp dispatch("update", args), do: update(args)
  defp dispatch("remove", %{"name" => name}), do: remove(name)
  defp dispatch("add_credential", args), do: add_credential(args)
  defp dispatch("remove_credential", %{"name" => name}), do: remove_credential(name)
  defp dispatch(other, _args), do: {:error, "unknown or incomplete action: #{other}"}

  @fields ~w(url description method headers credential params untrusted timeout_ms)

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

  defp update(args) do
    name = args["name"]

    case Config.http_tools()[name] do
      nil ->
        {:error, "no HTTP tool named #{name}; use add to create it"}

      current ->
        changes = Map.take(args, @fields ++ ["remove_headers"])
        definition = HttpTools.merge(current, changes)

        with :ok <- HttpTools.validate(name, definition) do
          Config.put_http_tool(name, definition)
          secrets = Pepe.Secrets.plaintext_in(changes["headers"] || %{})

          {:ok,
           "HTTP tool #{name} updated." <>
             Pepe.Secrets.warning(secrets, "the HTTP tool #{name}") <> HttpTools.credential_warning(definition)}
        end
    end
  end

  defp add_credential(args) do
    name = args["name"]
    credential = Credential.normalize(args)

    with :ok <- Credential.validate(name, credential) do
      Config.put_http_credential(name, credential)

      saved = "Credential #{name} saved. Use it in a call with `credential`: \"#{name}\"."
      secrets = Credential.plaintext(credential)

      unresolved =
        case Credential.header(credential) do
          {:ok, _} -> ""
          :error -> HttpTools.unresolved_warning("the credential #{name}")
        end

      {:ok, saved <> Pepe.Secrets.warning(secrets, "the credential #{name}") <> unresolved}
    end
  end

  defp remove_credential(name) do
    cond do
      not Map.has_key?(Credential.all(), name) ->
        {:error, "no credential named #{name}"}

      (calls = Credential.used_by(name)) != [] ->
        {:error, "#{name} is used by #{Enum.join(Enum.sort(calls), ", ")}; change those first"}

      true ->
        Config.delete_http_credential(name)
        {:ok, "Credential #{name} removed."}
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
    calls =
      case Config.http_tools() do
        m when map_size(m) == 0 -> "No HTTP tools configured."
        tools -> tools |> Enum.sort() |> Enum.map_join("\n", &line/1)
      end

    case Enum.sort(Credential.all()) do
      [] -> calls
      list -> calls <> "\nCredentials: " <> Enum.map_join(list, ", ", fn {name, c} -> "#{name} (#{c["type"]})" end)
    end
  end

  defp line({name, cfg}) do
    params = cfg["params"] |> Kernel.||(%{}) |> Map.keys() |> Enum.sort() |> Enum.join(", ")

    "• http__#{name}: #{cfg["method"] || "POST"} #{host(cfg["url"])} " <>
      "(#{signs_in(cfg)}; params: #{if params == "", do: "none", else: params})"
  end

  defp signs_in(%{"credential" => name}) when is_binary(name), do: "credential #{name}"
  defp signs_in(%{"headers" => headers}) when is_map(headers) and map_size(headers) > 0, do: "with headers"
  defp signs_in(_cfg), do: "no headers"

  # Only the host, never the path or a query: a webhook path is often itself the secret.
  defp host(url) do
    case URI.parse(to_string(url)) do
      %URI{host: host} when is_binary(host) -> host
      _ -> "?"
    end
  end
end
