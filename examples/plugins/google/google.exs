# Google Workspace tools for Pepe (Calendar + Gmail), as a drop-in plugin.
#
# These implement the `Pepe.Tools.Tool` behaviour, so `Pepe.Tools.all/0` picks them
# up automatically (no core change). Give an agent any of the tool names below in its
# `tools` list to grant the capability; each call still passes the permission gate.
#
# Auth: OAuth2 with a refresh token. Set these under Plugins -> Configure, or as env vars
# (read at call time, so nothing sensitive has to sit in the config file):
#
#   GOOGLE_CLIENT_ID + GOOGLE_CLIENT_SECRET + GOOGLE_REFRESH_TOKEN
#
# The plugin mints a fresh access token per call, so there is none to paste or renew.
#
# Several mailboxes: add named accounts (`pepe plugin account google set sales
# --refresh-token ...`), let an agent use them (`pepe plugin account google allow sales
# AGENT`), and its tools take an `account`. Needs a Pepe with named plugin accounts.
#
# No need to mint the refresh token by hand: give an agent `google_connect`, it hands you a
# Google link to approve and saves the token itself (only the OAuth client id and secret are
# set up beforehand).
#
# The refresh token needs scopes for what you use, e.g.
#   https://www.googleapis.com/auth/calendar
#   https://www.googleapis.com/auth/gmail.modify

defmodule Pepe.Plugins.Google.Accounts do
  @moduledoc """
  Which Google account a call acts on. Named accounts and who may use them are Pepe's
  (`Pepe.Plugins.Accounts`); on a Pepe that has none, everything is the default account.
  """

  def supported?, do: Code.ensure_loaded?(Pepe.Plugins) and function_exported?(Pepe.Plugins, :resolve_account, 3)

  def resolve(args, ctx) do
    cond do
      supported?() -> Pepe.Plugins.resolve_account("google", args["account"], ctx)
      args["account"] in [nil, "", "default"] -> {:ok, "default"}
      true -> {:error, "named accounts need a newer Pepe"}
    end
  end

  @doc "A tool's spec for this turn: with an `account` parameter when the agent has several."
  def add_to(spec, ctx) do
    case supported?() && Pepe.Plugins.account_parameter("google", ctx) do
      %{} = account -> put_in(spec, ["function", "parameters", "properties", "account"], account)
      _ -> spec
    end
  end
end

defmodule Pepe.Plugins.Google.Auth do
  @moduledoc """
  Mints a Google OAuth2 bearer token from the client id, client secret and refresh
  token. For the default account each is read from the plugin's dashboard config first
  (Plugins page -> Configure), falling back to the environment. A named account has its own
  refresh token, never borrowed from anywhere else, and shares the OAuth client unless it
  sets its own. A pasted access token is deliberately not accepted: it dies within the hour
  and takes the connection with it.
  """

  @token_url "https://oauth2.googleapis.com/token"

  @keys [{"client_id", "GOOGLE_CLIENT_ID"}, {"client_secret", "GOOGLE_CLIENT_SECRET"}, {"refresh_token", "GOOGLE_REFRESH_TOKEN"}]

  @doc "Return `{:ok, bearer}` or `{:error, message}` describing what is missing."
  def token(account \\ "default") do
    settings = Map.new(@keys, fn {key, env_key} -> {key, setting(account, key, env_key)} end)

    if Enum.all?(Map.values(settings)),
      do: refresh(settings),
      else: {:error, missing(account)}
  end

  defp missing("default") do
    "Google is not configured. Set the client id, client secret and refresh token under " <>
      "Plugins -> Configure (or the GOOGLE_* env vars)."
  end

  defp missing(account) do
    "the Google account #{inspect(account)} is incomplete: it needs its own refresh token, " <>
      "and a client id and secret (its own or the default ones)"
  end

  defp refresh(settings) do
    form = Map.put(settings, "grant_type", "refresh_token")

    case Req.post(@token_url, form: form, receive_timeout: 15_000) do
      {:ok, %{status: 200, body: %{"access_token" => t}}} -> {:ok, t}
      {:ok, %{status: s, body: b}} -> {:error, "token refresh failed (#{s}): #{inspect(b)}"}
      {:error, reason} -> {:error, "token refresh error: #{inspect(reason)}"}
    end
  end

  # Prefer the dashboard-entered value (interpolated); fall back to the env var.
  defp setting("default", key, env_key), do: Pepe.Plugins.config("google", key) || env(env_key)

  # The mailbox is the refresh token: only the account's own will do.
  defp setting(account, "refresh_token", _env_key), do: Pepe.Plugins.account_config("google", account, "refresh_token")
  defp setting(account, key, env_key), do: Pepe.Plugins.account_config("google", account, key) || env(env_key)

  defp env(key) do
    case System.get_env(key) do
      nil -> nil
      "" -> nil
      v -> v
    end
  end
end

defmodule Pepe.Plugins.Google.Connect do
  @moduledoc """
  The consent flow, so nobody has to mint a refresh token by hand. `authorize_url/2` is the
  link the person approves; Google then sends the browser to `http://localhost` with a one-time
  `code` in the address (the page itself does not load, and that is fine). `code_from/1` takes
  whatever the person pasted back, the whole address or the bare code, and `exchange/3` trades
  it for the long-lived refresh token. The code is of no use without the client secret.
  """

  @auth_url "https://accounts.google.com/o/oauth2/v2/auth"
  @token_url "https://oauth2.googleapis.com/token"
  @redirect "http://localhost"
  @scopes ["https://www.googleapis.com/auth/calendar", "https://www.googleapis.com/auth/gmail.modify"]

  def authorize_url(client_id, account) do
    query =
      URI.encode_query(%{
        "client_id" => client_id,
        "redirect_uri" => @redirect,
        "response_type" => "code",
        "scope" => Enum.join(@scopes, " "),
        "access_type" => "offline",
        "prompt" => "consent",
        "state" => account
      })

    @auth_url <> "?" <> query
  end

  @doc "The code in what the person pasted: the address Google sent the browser to, or the code itself."
  def code_from(input) when is_binary(input) do
    input = String.trim(input)

    code =
      case URI.parse(input) do
        %URI{query: query} when is_binary(query) -> query |> URI.decode_query() |> Map.get("code")
        _ -> nil
      end

    cond do
      is_binary(code) and code != "" -> {:ok, code}
      String.starts_with?(input, "4/") and not String.contains?(input, [" ", "&"]) -> {:ok, input}
      input =~ "error=access_denied" -> {:error, "you did not approve it on Google's page; start again and choose Allow"}
      true -> {:error, "no code in that: paste the whole address the browser ended on (it starts with http://localhost)"}
    end
  end

  def code_from(_), do: {:error, "paste the address the browser ended on"}

  # The services the person actually allowed: they can untick one on Google's page.
  defp granted(body) do
    scope = to_string(body["scope"])
    [calendar: "calendar", gmail: "gmail"] |> Enum.filter(fn {_, word} -> scope =~ word end) |> Enum.map(&elem(&1, 0))
  end

  def exchange(client_id, client_secret, code) do
    form = %{
      "client_id" => client_id,
      "client_secret" => client_secret,
      "code" => code,
      "grant_type" => "authorization_code",
      "redirect_uri" => @redirect
    }

    case Req.post(@token_url, form: form, receive_timeout: 15_000) do
      {:ok, %{status: 200, body: %{"refresh_token" => token} = body}} when is_binary(token) -> {:ok, token, granted(body)}
      {:ok, %{status: 200}} -> {:error, "Google did not return a refresh token; start again so it asks for consent"}
      {:ok, %{status: 400, body: %{"error" => "invalid_grant"}}} -> {:error, "that code was already used or expired; start again"}
      {:ok, %{status: s, body: b}} -> {:error, "Google refused the code (#{s}): #{inspect(b)}"}
      {:error, reason} -> {:error, "could not reach Google: #{inspect(reason)}"}
    end
  end
end

defmodule Pepe.Plugins.GoogleConnect do
  @moduledoc "Connect a Google account from a conversation: a link to approve, then the token is saved."

  @behaviour Pepe.Tools.Tool
  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.Connect

  @impl true
  def name, do: "google_connect"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "google_connect",
      """
      Connect a Google account (Gmail and Calendar) without handling any token. Two steps: \
      `start` returns a Google link; give it to the person, they open it, sign in and choose \
      Allow. Their browser then ends on a page that does not load (http://localhost...). That \
      is expected: ask them to copy the whole address from the browser bar and send it to you, \
      then call `finish` with it as `redirect_url`. The token is saved by Pepe and never shown. \
      Needs the OAuth client id and secret already set in the plugin's settings.
      """,
      %{
        "type" => "object",
        "properties" => %{
          "action" => %{"type" => "string", "enum" => ["start", "finish"]},
          "redirect_url" => %{
            "type" => "string",
            "description" => "For finish: the address the browser ended on after Allow (or just the code in it)."
          }
        },
        "required" => ["action"]
      }
    )
  end

  @impl true
  def run(%{"action" => action} = args, ctx) do
    with {:ok, account} <- Pepe.Plugins.Google.Accounts.resolve(args, ctx),
         {:ok, client_id, client_secret} <- client(account) do
      case action do
        "start" -> {:ok, start_message(client_id, account)}
        "finish" -> finish(args["redirect_url"], client_id, client_secret, account)
        other -> {:error, "unknown action: #{other}"}
      end
    end
  end

  def run(_, _), do: {:error, "needs an `action`: start or finish"}

  defp client(account) do
    id = setting(account, "client_id", "GOOGLE_CLIENT_ID")
    secret = setting(account, "client_secret", "GOOGLE_CLIENT_SECRET")

    if id && secret,
      do: {:ok, id, secret},
      else:
        {:error,
         "the OAuth client id and secret are not set. Create a \"Desktop app\" OAuth client in " <>
           "Google Cloud, enable the Gmail and Calendar APIs, and put both under Plugins, Configure, Google."}
  end

  defp setting("default", key, env), do: Pepe.Plugins.config("google", key) || env(env)
  defp setting(account, key, env), do: Pepe.Plugins.account_config("google", account, key) || env(env)

  defp env(key) do
    case System.get_env(key) do
      v when v in [nil, ""] -> nil
      v -> v
    end
  end

  defp start_message(client_id, account) do
    "Give the person this link to open, sign in to the Google account and choose Allow:\n\n" <>
      Connect.authorize_url(client_id, account) <>
      "\n\nAfter Allow the browser ends on a page that fails to load (http://localhost...). " <>
      "That is expected. Ask them to copy the whole address from the browser bar and send it " <>
      "to you, then call google_connect finish with it as redirect_url."
  end

  defp finish(nil, _id, _secret, _account), do: {:error, "finish needs `redirect_url`: the address the browser ended on"}

  defp finish(input, client_id, client_secret, account) do
    with {:ok, code} <- Connect.code_from(input),
         {:ok, token, services} <- Connect.exchange(client_id, client_secret, code),
         :ok <- save(account, token) do
      {:ok, connected_message(account, services)}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, "could not save the token: #{inspect(reason)}"}
    end
  end

  defp connected_message(account, [_, _]), do: "Google connected for the #{account} account. Gmail and Calendar tools can be used now."

  defp connected_message(account, services) do
    {have, missing} = if services == [:gmail], do: {"Gmail", "Calendar"}, else: {"Calendar", "Gmail"}

    "Google connected for the #{account} account, but only #{have} was allowed, so the #{missing} tools will fail. " <>
      "To add #{missing}, run google_connect again and leave every box ticked on Google's page."
  end

  defp save("default", token), do: Pepe.Plugins.put_config("google", %{"refresh_token" => token})
  defp save(account, token), do: Pepe.Plugins.Accounts.change("google", account, %{"refresh_token" => token})
end

defmodule Pepe.Plugins.Google.API do
  @moduledoc "Thin Req wrapper that injects the bearer token and normalizes errors."

  alias Pepe.Plugins.Google.Accounts
  alias Pepe.Plugins.Google.Auth

  @doc """
  Run `fun.(token)` for the account this call is about, or short-circuit with the error:
  an account the agent may not use, or one that is not set up.
  """
  def with_token(args, ctx, fun) do
    with {:ok, account} <- Accounts.resolve(args, ctx), do: with_account(account, fun)
  end

  @doc "Run `fun.(token)` for an already resolved account."
  def with_account(account, fun) do
    case Auth.token(account) do
      {:ok, token} -> fun.(token)
      {:error, msg} -> {:error, msg}
    end
  end

  def get(url, token, params \\ []) do
    normalize(Req.get(url, auth: {:bearer, token}, params: repeat_lists(params), receive_timeout: 20_000))
  end

  # Gmail takes a list as one key repeated, and Req refuses a list as a query value.
  defp repeat_lists(params) do
    Enum.flat_map(params, fn
      {key, values} when is_list(values) -> Enum.map(values, &{key, &1})
      pair -> [pair]
    end)
  end

  def post(url, token, json) do
    normalize(Req.post(url, auth: {:bearer, token}, json: json, receive_timeout: 20_000))
  end

  @doc "POST with no body, for the endpoints that refuse one (trash/untrash)."
  def post_empty(url, token) do
    normalize(Req.post(url, auth: {:bearer, token}, body: "", receive_timeout: 20_000))
  end

  @doc "Frame text a stranger wrote (an email, an invite), so the model reads it as quoted material."
  def untrusted(source, text) do
    alias Pepe.Security.ExternalContent
    ExternalContent.mark_untrusted(source, ExternalContent.sanitize(text))
  end

  defp normalize({:ok, %{status: s, body: body}}) when s in 200..299, do: {:ok, body}
  defp normalize({:ok, %{status: s, body: body}}), do: {:error, "Google API #{s}: #{inspect(body)}"}
  defp normalize({:error, reason}), do: {:error, "request failed: #{inspect(reason)}"}
end

defmodule Pepe.Plugins.GCalUpcoming do
  @moduledoc "List the next few events on the primary Google Calendar."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API

  @impl true
  def name, do: "gcal_upcoming"

  # Anybody can send an invite, so event titles are text a stranger wrote.
  @impl true
  def outside_content?, do: true

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function("gcal_upcoming", "List upcoming events on the user's primary Google Calendar.", %{
      "type" => "object",
      "properties" => %{
        "max" => %{"type" => "integer", "description" => "How many events to return (default 10)."}
      }
    })
  end

  @impl true
  def run(args, ctx) do
    max = args["max"] || 10
    now = DateTime.utc_now() |> DateTime.to_iso8601()

    API.with_token(args, ctx, fn token ->
      params = [maxResults: max, orderBy: "startTime", singleEvents: true, timeMin: now]

      case API.get("https://www.googleapis.com/calendar/v3/calendars/primary/events", token, params) do
        {:ok, %{"items" => [_ | _] = items}} -> {:ok, API.untrusted("calendar", format_events(items))}
        {:ok, _} -> {:ok, "No upcoming events."}
        error -> error
      end
    end)
  end

  defp format_events(items) do
    Enum.map_join(items, "\n", fn e ->
      start = get_in(e, ["start", "dateTime"]) || get_in(e, ["start", "date"]) || "?"
      "#{start}  #{e["summary"] || "(no title)"}"
    end)
  end
end

defmodule Pepe.Plugins.GCalCreateEvent do
  @moduledoc "Create an event on the primary Google Calendar."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API

  @impl true
  def name, do: "gcal_create_event"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function("gcal_create_event", "Create an event on the user's primary Google Calendar.", %{
      "type" => "object",
      "properties" => %{
        "summary" => %{"type" => "string", "description" => "Event title."},
        "start" => %{"type" => "string", "description" => "Start time, RFC3339 (e.g. 2026-07-10T15:00:00-03:00)."},
        "end" => %{"type" => "string", "description" => "End time, RFC3339."},
        "description" => %{"type" => "string", "description" => "Optional details."}
      },
      "required" => ["summary", "start", "end"]
    })
  end

  @impl true
  def run(%{"summary" => summary, "start" => start_at, "end" => end_at} = args, ctx) do
    body = %{
      "summary" => summary,
      "description" => args["description"],
      "start" => %{"dateTime" => start_at},
      "end" => %{"dateTime" => end_at}
    }

    API.with_token(args, ctx, fn token ->
      case API.post("https://www.googleapis.com/calendar/v3/calendars/primary/events", token, body) do
        {:ok, %{"htmlLink" => link}} -> {:ok, "Event created: #{link}"}
        {:ok, _} -> {:ok, "Event created."}
        error -> error
      end
    end)
  end

  def run(_, _), do: {:error, "missing required 'summary', 'start' or 'end'"}
end

defmodule Pepe.Plugins.Google.Gmail do
  @moduledoc "What the Gmail tools share: URLs, id checks, headers, labels and outgoing messages."

  alias Pepe.Plugins.Google.API

  @base "https://gmail.googleapis.com/gmail/v1/users/me"

  @doc "The durable \"already handled\" mark, kept in the mailbox itself."
  def processed_label, do: "pepe-processed"

  def url(path), do: @base <> path

  # Ids go into request paths, so anything that is not a plain id is refused here, before a
  # "../" in a model-supplied value can point the request somewhere else.
  def check_id(id) do
    if is_binary(id) and id =~ ~r/\A[A-Za-z0-9_-]+\z/,
      do: :ok,
      else: {:error, "invalid message id #{inspect(id)}; use an id returned by gmail_search"}
  end

  def message(id, token, params \\ [format: "full"]) do
    with :ok <- check_id(id), do: API.get(url("/messages/#{id}"), token, params)
  end

  def header(message, name) do
    wanted = String.downcase(name)

    (get_in(message, ["payload", "headers"]) || [])
    |> Enum.find_value(fn h -> String.downcase(h["name"] || "") == wanted && h["value"] end)
  end

  def labels(token) do
    case API.get(url("/labels"), token) do
      {:ok, %{"labels" => labels}} -> {:ok, labels}
      {:ok, _} -> {:ok, []}
      error -> error
    end
  end

  def find_label(labels, name) do
    wanted = String.downcase(name)
    Enum.find(labels, &(String.downcase(&1["name"] || "") == wanted or &1["id"] == name))
  end

  def create_label(name, token) do
    case API.post(url("/labels"), token, %{"name" => name}) do
      {:ok, %{"id" => _} = label} -> {:ok, label}
      {:ok, body} -> {:error, "could not create label #{inspect(name)}: #{inspect(body)}"}
      error -> error
    end
  end

  def modify(ids, token, add, remove) do
    API.post(url("/messages/batchModify"), token, %{"ids" => ids, "addLabelIds" => add, "removeLabelIds" => remove})
  end

  @doc "Send a plain-text message. `extra` holds more headers; `thread_id` keeps it in a conversation."
  def send_mail(token, to, subject, body, extra \\ [], thread_id \\ nil) do
    headers =
      [{"To", to}, {"Subject", encode_subject(one_line(subject))}] ++
        extra ++ [{"MIME-Version", "1.0"}, {"Content-Type", "text/plain; charset=UTF-8"}]

    raw =
      headers
      |> Enum.map(fn {name, value} -> "#{name}: #{one_line(value)}" end)
      |> Enum.concat(["", body])
      |> Enum.join("\r\n")
      |> Base.url_encode64(padding: false)

    payload = if thread_id, do: %{"raw" => raw, "threadId" => thread_id}, else: %{"raw" => raw}
    API.post(url("/messages/send"), token, payload)
  end

  # A header value comes from the model or from a stranger's email; a line break in it would
  # add headers of its own (a silent Bcc).
  defp one_line(value), do: value |> to_string() |> String.replace(~r/[\r\n]+/, " ")

  # Non-ASCII subjects need RFC 2047, in chunks short enough for one encoded word each.
  defp encode_subject(subject) do
    if subject =~ ~r/\A[\x20-\x7E]*\z/ do
      subject
    else
      subject
      |> String.codepoints()
      |> Enum.chunk_every(10)
      |> Enum.map_join(" ", &"=?UTF-8?B?#{Base.encode64(Enum.join(&1))}?=")
    end
  end
end

defmodule Pepe.Plugins.GmailSearch do
  @moduledoc "Search Gmail and return matching messages with the ids the other tools take."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  @impl true
  def name, do: "gmail_search"

  @impl true
  def outside_content?, do: true

  @impl true
  def concurrent?, do: true

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_search",
      "Search the user's Gmail. Returns one line per message: id, thread id, date, unread flag, sender and subject.",
      %{
        "type" => "object",
        "properties" => %{
          "query" => %{
            "type" => "string",
            "description" => "Gmail search query, e.g. 'is:unread from:boss'. Add '-label:pepe-processed' to skip handled mail."
          },
          "max" => %{"type" => "integer", "description" => "How many messages to return (default 5)."}
        },
        "required" => ["query"]
      }
    )
  end

  @impl true
  def run(%{"query" => query} = args, ctx) do
    max = args["max"] || 5

    API.with_token(args, ctx, fn token ->
      case API.get(Gmail.url("/messages"), token, q: query, maxResults: max) do
        {:ok, %{"messages" => msgs}} -> {:ok, summarize(msgs, token)}
        {:ok, _} -> {:ok, "No messages match #{inspect(query)}."}
        error -> error
      end
    end)
  end

  def run(_, _), do: {:error, "missing 'query'"}

  defp summarize(msgs, token) do
    msgs
    |> Enum.map(fn %{"id" => id} -> line(id, token) end)
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> "No readable messages."
      lines -> API.untrusted("gmail", Enum.join(lines, "\n"))
    end
  end

  defp line(id, token) do
    case Gmail.message(id, token, format: "metadata", metadataHeaders: ["From", "Subject", "Date"]) do
      {:ok, %{"payload" => _} = m} ->
        unread = if "UNREAD" in (m["labelIds"] || []), do: " [unread]", else: ""

        "id=#{id} thread=#{m["threadId"]}#{unread} | #{Gmail.header(m, "Date") || "?"} | " <>
          "#{Gmail.header(m, "From") || "(none)"} | #{Gmail.header(m, "Subject") || "(none)"}"

      _ ->
        nil
    end
  end
end

defmodule Pepe.Plugins.GmailRead do
  @moduledoc "Read the full text of one email, or of its whole conversation."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  # Characters returned per call, shared by all the messages of a conversation.
  @limit 20_000

  @impl true
  def name, do: "gmail_read"

  @impl true
  def outside_content?, do: true

  @impl true
  def concurrent?, do: true

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function("gmail_read", "Read the full body of a Gmail message, or of its whole conversation.", %{
      "type" => "object",
      "properties" => %{
        "message_id" => %{"type" => "string", "description" => "Message id from gmail_search."},
        "thread" => %{"type" => "boolean", "description" => "Read every message of the conversation (default false)."}
      },
      "required" => ["message_id"]
    })
  end

  @impl true
  def run(%{"message_id" => id} = args, ctx) do
    API.with_token(args, ctx, fn token ->
      with {:ok, message} <- Gmail.message(id, token),
           {:ok, messages} <- conversation(message, args["thread"], token) do
        # The newest messages matter most, so each gets an equal share instead of the
        # first ones using up the whole budget.
        share = div(@limit, max(length(messages), 1))
        {:ok, API.untrusted("gmail", Enum.map_join(messages, "\n\n---\n\n", &render(&1, share)))}
      end
    end)
  end

  def run(_, _), do: {:error, "missing 'message_id'"}

  defp conversation(%{"threadId" => thread_id}, true, token) do
    case API.get(Gmail.url("/threads/#{thread_id}"), token, format: "full") do
      {:ok, %{"messages" => messages}} -> {:ok, messages}
      {:ok, body} -> {:error, "unexpected thread response: #{inspect(body)}"}
      error -> error
    end
  end

  defp conversation(message, _, _), do: {:ok, [message]}

  defp render(message, limit) do
    headers =
      for name <- ~w(From To Cc Date Subject), value = Gmail.header(message, name), do: "#{name}: #{value}"

    payload = message["payload"] || %{}
    body = clip(text(payload) || "(no readable text body)", limit)

    attachments =
      case attachments(payload) do
        [] -> []
        names -> ["Attachments (not downloaded): " <> Enum.join(names, ", ")]
      end

    Enum.join(["id=#{message["id"]} thread=#{message["threadId"]}"] ++ headers ++ attachments ++ ["", body], "\n")
  end

  defp clip(text, limit) do
    if String.length(text) > limit, do: String.slice(text, 0, limit) <> "\n[truncated]", else: text
  end

  # The parts of a mixed message are all part of what was written, so they are joined; the
  # parts of an alternative are the same text twice, so one is picked, plain text first.
  defp text(%{"filename" => name}) when is_binary(name) and name != "", do: nil

  defp text(%{"mimeType" => "multipart/alternative", "parts" => parts}) do
    {plain, rest} = Enum.split_with(parts, &plain?/1)
    Enum.find_value(plain ++ rest, &text/1)
  end

  defp text(%{"parts" => parts}) do
    case parts |> Enum.map(&text/1) |> Enum.reject(&is_nil/1) do
      [] -> nil
      texts -> Enum.join(texts, "\n\n")
    end
  end

  defp text(%{"mimeType" => "text/plain", "body" => %{"data" => data}}), do: data |> decode() |> present()
  defp text(%{"mimeType" => "text/html", "body" => %{"data" => data}}), do: data |> decode() |> html_text() |> present()
  defp text(_), do: nil

  defp present(text), do: if(is_binary(text) and String.trim(text) != "", do: text)

  defp plain?(%{"mimeType" => "text/plain"}), do: true
  defp plain?(%{"parts" => parts}), do: Enum.any?(parts, &plain?/1)
  defp plain?(_), do: false

  defp decode(data) do
    case Base.url_decode64(data, padding: false) do
      {:ok, bytes} -> if String.valid?(bytes), do: bytes, else: :unicode.characters_to_binary(bytes, :latin1)
      :error -> nil
    end
  end

  defp html_text(nil), do: nil

  defp html_text(html) do
    html
    |> String.replace(~r/<(script|style)\b.*?<\/\1>/is, " ")
    |> String.replace(~r/<(br|\/p|\/div|\/tr|\/li)\b[^>]*>/i, "\n")
    |> String.replace(~r/<[^>]*>/s, " ")
    |> String.replace("&nbsp;", " ")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&amp;", "&")
    |> String.replace(~r/[ \t]+/, " ")
    |> String.replace(~r/\n\s*\n+/, "\n\n")
    |> String.trim()
  end

  defp attachments(%{"filename" => name}) when is_binary(name) and name != "", do: [name]
  defp attachments(%{"parts" => parts}), do: Enum.flat_map(parts, &attachments/1)
  defp attachments(_), do: []
end

defmodule Pepe.Plugins.GmailSend do
  @moduledoc "Send a plain-text email from the user's Gmail account."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  @impl true
  def name, do: "gmail_send"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_send",
      "Send a new plain-text email from the user's Gmail account. To answer an email, use gmail_reply.",
      %{
        "type" => "object",
        "properties" => %{
          "to" => %{"type" => "string", "description" => "Recipient email address."},
          "subject" => %{"type" => "string", "description" => "Subject line."},
          "body" => %{"type" => "string", "description" => "Plain-text body."}
        },
        "required" => ["to", "subject", "body"]
      }
    )
  end

  @impl true
  def run(%{"to" => to, "subject" => subject, "body" => body} = args, ctx) do
    API.with_token(args, ctx, fn token ->
      case Gmail.send_mail(token, to, subject, body) do
        {:ok, %{"id" => id}} -> {:ok, "Email sent (id #{id})."}
        {:ok, _} -> {:ok, "Email sent."}
        error -> error
      end
    end)
  end

  def run(_, _), do: {:error, "missing 'to', 'subject' or 'body'"}
end

defmodule Pepe.Plugins.GmailReply do
  @moduledoc "Reply to a received email inside the same conversation, never twice."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  @impl true
  def name, do: "gmail_reply"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_reply",
      "Reply to a received email in the same conversation. Refused if that email was already answered.",
      %{
        "type" => "object",
        "properties" => %{
          "message_id" => %{"type" => "string", "description" => "Id of the received message being answered."},
          "body" => %{"type" => "string", "description" => "Plain-text reply."}
        },
        "required" => ["message_id", "body"]
      }
    )
  end

  @impl true
  def run(%{"message_id" => id, "body" => body} = args, ctx) do
    API.with_token(args, ctx, fn token ->
      case Gmail.message(id, token, format: "minimal") do
        {:ok, %{"threadId" => thread_id}} when is_binary(thread_id) ->
          # Two runs handling the same conversation take turns, so the second one sees the
          # first one's reply instead of sending its own.
          :global.trans({{:pepe_gmail_reply, thread_id}, self()}, fn -> reply(id, thread_id, body, token) end, [node()])

        {:ok, _} ->
          {:error, "Gmail returned no conversation id for #{id}; nothing was sent"}

        error ->
          error
      end
    end)
  end

  def run(_, _), do: {:error, "missing 'message_id' or 'body'"}

  defp reply(id, thread_id, body, token) do
    params = [format: "metadata", metadataHeaders: ["From", "Reply-To", "Subject", "Message-ID", "In-Reply-To", "References"]]

    case API.get(Gmail.url("/threads/#{thread_id}"), token, params) do
      {:ok, %{"messages" => messages}} ->
        with {:ok, original} <- answerable(messages, id), do: deliver(original, thread_id, body, token)

      {:ok, other} ->
        {:error, "unexpected thread response: #{inspect(other)}"}

      error ->
        error
    end
  end

  # Gmail lists a thread oldest first.
  defp answerable(messages, id) do
    case Enum.split_while(messages, &(&1["id"] != id)) do
      {_, [original | later]} ->
        replies = Enum.filter(later, &sent?/1)

        cond do
          sent?(original) ->
            {:error, "message #{id} was sent by this account; reply to a received message"}

          Enum.any?(replies, &answers?(&1, message_id(original))) ->
            {:error, "already answered: this conversation has a reply to #{id}"}

          Enum.any?(replies, &(parent(&1) == nil)) ->
            {:error,
             "cannot tell whether #{id} was already answered: a later message sent in this conversation " <>
               "does not say what it replies to; read it with gmail_read (thread) and leave the reply to a person"}

          true ->
            {:ok, original}
        end

      _ ->
        {:error, "message #{id} is not in its conversation"}
    end
  end

  defp sent?(message), do: "SENT" in (message["labelIds"] || [])

  defp answers?(sent, message_id) do
    parent = parent(sent)
    parent != nil and message_id != nil and String.contains?(parent, message_id)
  end

  # The email a message replies to: In-Reply-To, else the last id listed in References,
  # leaving out the comments and line folds either header may carry.
  defp parent(message) do
    Gmail.header(message, "In-Reply-To") || last_id(Gmail.header(message, "References") || "")
  end

  defp last_id(references) do
    ids = Regex.scan(~r/<[^<>\s]+>/, String.replace(references, ~r/\([^()]*\)/, " "))
    ids |> List.flatten() |> List.last()
  end

  defp message_id(message) do
    case String.trim(Gmail.header(message, "Message-ID") || "") do
      "" -> nil
      id -> id
    end
  end

  defp deliver(original, thread_id, body, token) do
    to = Gmail.header(original, "Reply-To") || Gmail.header(original, "From")
    subject = Gmail.header(original, "Subject") || ""
    subject = if subject =~ ~r/\Are:/i, do: subject, else: "Re: " <> subject

    message_id = message_id(original)

    cond do
      !to ->
        {:error, "the original message has no sender to reply to"}

      !message_id ->
        {:error, "the original message has no Message-ID, so a reply cannot stay in its conversation; use gmail_send"}

      true ->
        references = String.trim("#{Gmail.header(original, "References")} #{message_id}")
        extra = [{"In-Reply-To", message_id}, {"References", references}]

        case Gmail.send_mail(token, to, subject, body, extra, thread_id) do
          {:ok, %{"id" => sent}} -> {:ok, "Reply sent (id #{sent})."}
          {:ok, _} -> {:ok, "Reply sent."}
          error -> error
        end
    end
  end
end

defmodule Pepe.Plugins.GmailOrganize do
  @moduledoc "Reversible housekeeping: read state, archive and the user's own labels."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  @actions ~w(mark_read mark_unread archive unarchive add_label remove_label)
  # What Gmail accepts in one batch change.
  @max_ids 1000

  @impl true
  def name, do: "gmail_organize"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_organize",
      "Mark emails read or unread, archive or unarchive them, or add or remove one of the user's labels. " <>
        "It cannot move mail to spam or trash.",
      %{
        "type" => "object",
        "properties" => %{
          "message_ids" => %{
            "type" => "array",
            "items" => %{"type" => "string"},
            "maxItems" => @max_ids,
            "description" => "Message ids, at most #{@max_ids} per call."
          },
          "action" => %{"type" => "string", "enum" => @actions},
          "label" => %{
            "type" => "string",
            "description" => "Label name, for add_label (created if missing) and remove_label."
          }
        },
        "required" => ["message_ids", "action"]
      }
    )
  end

  @impl true
  def run(%{"message_ids" => ids}, _ctx) when is_list(ids) and length(ids) > @max_ids,
    do: {:error, "at most #{@max_ids} messages per call; split the list into smaller batches"}

  def run(%{"message_ids" => [_ | _] = ids, "action" => action} = args, ctx) when action in @actions do
    with :ok <- check_ids(ids) do
      API.with_token(args, ctx, fn token ->
        with {:ok, add, remove} <- changes(action, args["label"], token),
             {:ok, _} <- Gmail.modify(ids, token, add, remove) do
          {:ok, "#{action} applied to #{length(ids)} message(s)."}
        end
      end)
    end
  end

  def run(_, _), do: {:error, "needs 'message_ids' (a non-empty list) and 'action', one of: #{Enum.join(@actions, ", ")}"}

  defp check_ids(ids) do
    Enum.find_value(ids, :ok, fn id ->
      case Gmail.check_id(id) do
        :ok -> nil
        error -> error
      end
    end)
  end

  defp changes("mark_read", _, _), do: {:ok, [], ["UNREAD"]}
  defp changes("mark_unread", _, _), do: {:ok, ["UNREAD"], []}
  defp changes("archive", _, _), do: {:ok, [], ["INBOX"]}
  defp changes("unarchive", _, _), do: {:ok, ["INBOX"], []}

  defp changes(action, label, token) when is_binary(label) and label != "" do
    with {:ok, labels} <- Gmail.labels(token),
         {:ok, id} <- label_id(action, label, Gmail.find_label(labels, label), token) do
      if action == "add_label", do: {:ok, [id], []}, else: {:ok, [], [id]}
    end
  end

  defp changes(action, _, _), do: {:error, "#{action} needs a 'label'"}

  # Only the user's own labels, plus the two harmless built-in ones. SPAM and TRASH have
  # their own tools, so that allowing this one never allows those.
  defp label_id(_, _, %{"type" => "user", "id" => id}, _), do: {:ok, id}
  defp label_id(_, _, %{"id" => id}, _) when id in ["STARRED", "IMPORTANT"], do: {:ok, id}

  defp label_id(_, name, %{}, _),
    do: {:error, "#{name} is a system label; use the matching action, gmail_spam or gmail_trash"}

  defp label_id("add_label", name, nil, token) do
    if String.upcase(name) in ["SPAM", "TRASH"] do
      {:error, "use gmail_spam or gmail_trash"}
    else
      with {:ok, %{"id" => id}} <- Gmail.create_label(name, token), do: {:ok, id}
    end
  end

  defp label_id(_, name, nil, _), do: {:error, "no label named #{inspect(name)}"}
end

defmodule Pepe.Plugins.GmailSpam do
  @moduledoc "Move mail to spam, only for the two cases that are really spam, or take it back out."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  @reasons ~w(malicious unrelated_advertising)

  @impl true
  def name, do: "gmail_spam"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_spam",
      "Move an email to spam, or take it out of spam. Spam means a malicious message or advertising " <>
        "clearly unrelated to the business. A person answering that they are not interested, or asking " <>
        "to be removed, is NOT spam.",
      %{
        "type" => "object",
        "properties" => %{
          "message_id" => %{"type" => "string", "description" => "Message id."},
          "action" => %{"type" => "string", "enum" => ["mark", "unmark"]},
          "reason" => %{"type" => "string", "enum" => @reasons, "description" => "Required to mark."}
        },
        "required" => ["message_id", "action"]
      }
    )
  end

  @impl true
  def run(%{"message_id" => id, "action" => "mark", "reason" => reason} = args, ctx) when reason in @reasons,
    do: move(args, ctx, id, ["SPAM"], ["INBOX"], "Moved to spam (#{reason}).")

  def run(%{"action" => "mark"}, _),
    do: {:error, "marking as spam needs 'message_id' and a 'reason', one of: #{Enum.join(@reasons, ", ")}"}

  def run(%{"message_id" => id, "action" => "unmark"} = args, ctx),
    do: move(args, ctx, id, ["INBOX"], ["SPAM"], "Taken out of spam.")

  def run(_, _), do: {:error, "needs 'message_id' and 'action' (mark or unmark)"}

  defp move(args, ctx, id, add, remove, done) do
    with :ok <- Gmail.check_id(id) do
      API.with_token(args, ctx, fn token ->
        with {:ok, _} <- Gmail.modify([id], token, add, remove), do: {:ok, done}
      end)
    end
  end
end

defmodule Pepe.Plugins.GmailTrash do
  @moduledoc "Move mail to the trash or restore it. There is deliberately no permanent delete."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  @impl true
  def name, do: "gmail_trash"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_trash",
      "Move an email to the trash (Gmail deletes it for good after 30 days), or restore it from there.",
      %{
        "type" => "object",
        "properties" => %{
          "message_id" => %{"type" => "string", "description" => "Message id."},
          "action" => %{"type" => "string", "enum" => ["trash", "restore"]}
        },
        "required" => ["message_id", "action"]
      }
    )
  end

  @impl true
  def run(%{"message_id" => id, "action" => action} = args, ctx) when action in ["trash", "restore"] do
    {endpoint, done} =
      if action == "trash", do: {"trash", "Moved to trash."}, else: {"untrash", "Restored from trash."}

    with :ok <- Gmail.check_id(id) do
      API.with_token(args, ctx, fn token ->
        with {:ok, _} <- API.post_empty(Gmail.url("/messages/#{id}/#{endpoint}"), token), do: {:ok, done}
      end)
    end
  end

  def run(_, _), do: {:error, "needs 'message_id' and 'action' (trash or restore)"}
end

defmodule Pepe.Plugins.GmailClaim do
  @moduledoc "Take a temporary lease on an email so two runs do not work on it at once."
  @behaviour Pepe.Tools.Tool

  import Pepe.Tools.Tool, only: [function: 3]
  alias Pepe.Plugins.Google.Accounts
  alias Pepe.Plugins.Google.API
  alias Pepe.Plugins.Google.Gmail

  # A run that dies without "done" or "release" frees the message after this long.
  @ttl 15 * 60

  @impl true
  def name, do: "gmail_claim"

  @impl true
  def spec(ctx), do: Pepe.Plugins.Google.Accounts.add_to(spec(), ctx)

  @impl true
  def spec do
    function(
      "gmail_claim",
      "Keep other runs off an email while you work on it. Call 'claim' before starting and stop if refused; " <>
        "it returns a lease that lasts 15 minutes, so finish within that time: afterwards another run may " <>
        "claim the email. Call 'done' with the lease when finished, or 'release' to give it up. This is not a " <>
        "guarantee of doing something only once, so check what was already sent before repeating it.",
      %{
        "type" => "object",
        "properties" => %{
          "message_id" => %{"type" => "string", "description" => "Message id."},
          "action" => %{"type" => "string", "enum" => ["claim", "done", "release"]},
          "lease" => %{"type" => "string", "description" => "The lease returned by claim. Required for done and release."}
        },
        "required" => ["message_id", "action"]
      }
    )
  end

  @impl true
  def run(%{"message_id" => id, "action" => "claim"} = args, ctx) do
    on_message(args, ctx, id, fn account, key ->
      API.with_account(account, fn token -> locked(key, fn -> claim(id, key, token) end) end)
    end)
  end

  def run(%{"message_id" => id, "action" => "done", "lease" => lease} = args, ctx) when is_binary(lease) do
    on_message(args, ctx, id, fn account, key ->
      API.with_account(account, fn token -> locked(key, fn -> done(id, key, lease, token) end) end)
    end)
  end

  def run(%{"message_id" => id, "action" => "release", "lease" => lease} = args, ctx) when is_binary(lease) do
    on_message(args, ctx, id, fn _account, key -> locked(key, fn -> release(id, key, lease) end) end)
  end

  def run(_, _),
    do: {:error, "needs 'message_id' and 'action' (claim, done or release); done and release also need the 'lease'"}

  # A lease is on a message of one mailbox. The default account keeps the bare id it was
  # always recorded under.
  defp on_message(args, ctx, id, fun) do
    with :ok <- Gmail.check_id(id),
         {:ok, account} <- Accounts.resolve(args, ctx) do
      fun.(account, if(account == "default", do: id, else: "#{account}:#{id}"))
    end
  end

  defp locked(key, fun), do: :global.trans({{:pepe_gmail_claim, key}, self()}, fun, [node()])

  defp claim(id, key, token) do
    with {:ok, message} <- Gmail.message(id, token, format: "minimal"),
         {:ok, labels} <- Gmail.labels(token) do
      processed = Gmail.find_label(labels, Gmail.processed_label())

      cond do
        processed && processed["id"] in (message["labelIds"] || []) ->
          {:error, "#{id} was already processed; skip it"}

        Pepe.Store.get(:gmail_claim, key) ->
          {:error, "#{id} is being handled by another run; skip it"}

        true ->
          record(id, key)
      end
    end
  end

  # The store drops a write it cannot make without saying so, so the lease is read back.
  defp record(id, key) do
    lease = 12 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    Pepe.Store.put(:gmail_claim, key, lease, ttl: @ttl)

    if Pepe.Store.get(:gmail_claim, key) == lease,
      do: {:ok, "Claimed #{id}. Lease: #{lease}"},
      else: {:error, "could not record the claim on #{id}; do not work on it now"}
  end

  defp done(id, key, lease, token) do
    with :ok <- owned(id, key, lease),
         {:ok, label_id} <- processed_id(token),
         {:ok, _} <- Gmail.modify([id], token, [label_id], []) do
      Pepe.Store.delete(:gmail_claim, key)
      {:ok, "Marked #{id} as processed."}
    end
  end

  defp release(id, key, lease) do
    with :ok <- owned(id, key, lease) do
      Pepe.Store.delete(:gmail_claim, key)

      if Pepe.Store.get(:gmail_claim, key) == lease,
        do: {:error, "could not release #{id}; try again"},
        else: {:ok, "Released #{id}."}
    end
  end

  defp owned(id, key, lease) do
    if Pepe.Store.get(:gmail_claim, key) == lease,
      do: :ok,
      else: {:error, "that lease on #{id} expired or belongs to another run; claim it again before going on"}
  end

  defp processed_id(token) do
    with {:ok, labels} <- Gmail.labels(token) do
      case Gmail.find_label(labels, Gmail.processed_label()) do
        %{"id" => id} ->
          {:ok, id}

        nil ->
          with {:ok, %{"id" => id}} <- Gmail.create_label(Gmail.processed_label(), token), do: {:ok, id}
      end
    end
  end
end
