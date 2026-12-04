# Chatwoot channel plugin for Pepe (a package: this file plus manifest.json).
#
# Install the package (a directory, a .tar.gz, or an http(s) URL to either):
#
#     mix pepe plugin install examples/plugins/chatwoot
#
# It registers a "chatwoot" webhook provider. Set Chatwoot up with an AgentBot whose
# outgoing webhook URL points at this connection:
#
#     https://YOUR_HOST/webhooks/<company>/chatwoot/<slug>
#
# Handoff is native: the agent only answers conversations Chatwoot marks "pending"
# (bot-owned). The moment a human agent takes the conversation (status "open"), Pepe
# goes quiet; when it returns to "pending", the agent resumes. No external glue needed.
#
# The agent can also act on the conversation it is answering, by ending its reply with a
# directive, which the channel carries out and never shows to the customer:
#
#     [[CHATWOOT_HANDOFF]]
#     message: I'm passing your case to a specialist.
#     reason: Asks about commission.
#
# Also RESOLVE (message, reason), NOTE (text), LABELS (labels) and PRIORITY (priority).
# A directive has no field for a conversation id: it only ever reaches the conversation
# being answered, and it needs no tool permission on a customer-facing agent.
defmodule Pepe.Plugins.Chatwoot do
  @behaviour Pepe.Webhooks.Provider

  alias Pepe.Config
  alias Pepe.Webhooks.Media

  require Logger

  # Conversation statuses the bot owns and may answer. A human taking over flips the
  # conversation to "open", which falls outside this set, so the agent stops.
  @bot_statuses ["pending"]

  @default_handoff_message "I'm passing your conversation to someone on our team."

  # Senders nobody reads: answering them goes nowhere, or starts two machines talking.
  @automatic_sender ~r/no[-_.]?reply|do[-_.]?not[-_.]?reply|mailer-daemon|postmaster/i

  @default_note_prefix "Handed off by the assistant. Reason:"

  @priorities ~w(urgent high medium low none)

  # How long a handoff that could not open the conversation remembers that the customer
  # was already told, so trying again does not tell them twice.
  @notice_ttl 60 * 60

  # How far the signed timestamp may be from our clock, so a captured request cannot be replayed later.
  @max_skew_seconds 300

  @impl true
  def name, do: "chatwoot"

  @impl true
  def label, do: "Chatwoot"

  @impl true
  def config_schema do
    [
      %{
        "key" => "base_url",
        "label" => "Chatwoot URL",
        "type" => "text",
        "hint" => "e.g. https://app.chatwoot.com or your self-hosted URL"
      },
      %{"key" => "account_id", "label" => "Account ID", "type" => "text", "hint" => "The numeric account id in your Chatwoot URL"},
      %{
        "key" => "api_token",
        "label" => "API access token",
        "type" => "secret",
        "hint" => "An AgentBot or agent access token; store as ${ENV_VAR}"
      },
      %{
        "key" => "webhook_secret",
        "label" => "Webhook secret (required)",
        "type" => "secret",
        "hint" => "The AgentBot's secret in Chatwoot; without it every incoming message is refused. Store as ${ENV_VAR}"
      },
      %{
        "key" => "handoff_message",
        "label" => "Handoff message",
        "type" => "text",
        "hint" => "Told to the customer on a handoff when the agent gives no message of its own"
      },
      %{
        "key" => "handoff_note_prefix",
        "label" => "Handoff note",
        "type" => "text",
        "hint" => "Starts the private note left for the team, before the agent's reason"
      },
      %{"key" => "handoff_team_id", "label" => "Handoff team ID", "type" => "text", "hint" => "Optional: the team a handoff goes to"},
      %{
        "key" => "handoff_assignee_id",
        "label" => "Handoff agent ID",
        "type" => "text",
        "hint" => "Optional: the person a handoff is assigned to"
      }
    ]
    |> Enum.map(&translated/1)
  end

  # The form follows Pepe's language (the manifest's "i18n" texts, "<key>_label" and
  # "<key>_hint"). A Pepe that cannot translate a plugin yet shows the English above.
  defp translated(%{"key" => key} = field) do
    if function_exported?(Pepe.Plugins, :text, 3) do
      field
      |> Map.put("label", Pepe.Plugins.text("chatwoot", key <> "_label", field["label"]))
      |> Map.put("hint", Pepe.Plugins.text("chatwoot", key <> "_hint", field["hint"]))
    else
      field
    end
  end

  # Chatwoot doesn't do a GET verification handshake.
  @impl true
  def verify(_config, _params), do: :error

  # Chatwoot signs each delivery with the AgentBot's secret:
  # X-Chatwoot-Signature is "sha256=" <> HMAC-SHA256(secret, "<X-Chatwoot-Timestamp>.<raw body>").
  @impl true
  def authenticate(config, raw_body, headers) do
    case Config.interpolate(provider_config(config)["webhook_secret"]) do
      secret when is_binary(secret) and secret != "" -> check_signature(secret, raw_body, headers)
      _ -> Pepe.Webhooks.Provider.unsigned_inbound("chatwoot")
    end
  end

  defp check_signature(secret, raw_body, headers) do
    timestamp = headers["x-chatwoot-timestamp"] || ""
    mac = :crypto.mac(:hmac, :sha256, secret, [timestamp, ".", raw_body])
    expected = "sha256=" <> Base.encode16(mac, case: :lower)

    if fresh?(timestamp) and Plug.Crypto.secure_compare(expected, headers["x-chatwoot-signature"] || ""),
      do: :ok,
      else: :error
  end

  defp fresh?(timestamp) do
    case Integer.parse(timestamp) do
      {seconds, ""} -> abs(System.system_time(:second) - seconds) <= @max_skew_seconds
      _ -> false
    end
  end

  # Only act on an incoming message in a bot-owned conversation. `from` is the Chatwoot
  # conversation id, so the reply goes back to the same conversation.
  @impl true
  def parse(%{"event" => "message_created"} = p) do
    incoming? = p["message_type"] in ["incoming", 0]
    status = get_in(p, ["conversation", "status"])
    conv_id = get_in(p, ["conversation", "id"]) || get_in(p, ["conversation", "display_id"])

    if incoming? and status in @bot_statuses and conv_id != nil and not automatic?(p),
      do: inbound(p, to_string(conv_id)),
      else: :ignore
  end

  def parse(_payload), do: :ignore

  defp inbound(p, conv_id) do
    media = attachments(p["attachments"])
    text = present(p["content"]) || subject_line(p)

    if text || media != [] do
      message = %{from: conv_id, text: text || "", id: to_string(p["id"] || ""), name: present(get_in(p, ["sender", "name"]))}
      {:ok, [if(media == [], do: message, else: Map.put(message, :media, media))]}
    else
      :ignore
    end
  end

  # An email can say everything in its subject.
  defp subject_line(p) do
    subject =
      present(get_in(p, ["content_attributes", "email", "subject"])) ||
        present(get_in(p, ["conversation", "additional_attributes", "mail_subject"]))

    subject && "Subject: " <> subject
  end

  defp automatic?(p) do
    email = get_in(p, ["content_attributes", "email"]) || %{}
    sender = present(get_in(p, ["sender", "email"])) || email["from"] |> List.wrap() |> List.first()

    email["auto_reply"] == true or automatic_sender?(sender)
  end

  defp automatic_sender?(address) when is_binary(address),
    do: address |> String.split("@") |> hd() |> String.match?(@automatic_sender)

  defp automatic_sender?(_), do: false

  defp attachments(list) when is_list(list) do
    Enum.flat_map(list, fn
      %{"data_url" => url, "file_type" => type} = a when is_binary(url) and url != "" ->
        case kind(type) do
          nil -> []
          kind -> [%{kind: kind, ref: url, filename: filename(url), size: a["file_size"]}]
        end

      _ ->
        []
    end)
  end

  defp attachments(_), do: []

  defp kind(type) when type in ["image", "audio", "video"], do: type
  defp kind("file"), do: "document"
  defp kind(_), do: nil

  defp filename(url) do
    case URI.parse(url).path do
      path when is_binary(path) -> path |> Path.basename() |> URI.decode()
      _ -> nil
    end
  end

  # An attachment's address must be on the connected Chatwoot. Where that redirects to (a
  # storage bucket) is checked by the downloader, which refuses internal addresses.
  @impl true
  def fetch_media(config, %{ref: url} = media) when is_binary(url) do
    base = to_string(provider_config(config)["base_url"])

    with :ok <- Media.within_cap(media[:size], config),
         true <- same_host?(url, base) || {:error, :bad_attachment_url} do
      Pepe.Webhooks.Media.Download.get(url, max_bytes: Media.max_bytes(config))
    end
  end

  def fetch_media(_config, _media), do: {:error, :no_attachment_url}

  defp same_host?(url, base) do
    host = URI.parse(url).host
    is_binary(host) and host == URI.parse(base).host
  end

  @impl true
  def channel_info(payload, _message), do: %{kind: :dm, name: present(get_in(payload, ["sender", "name"]))}

  @impl true
  def working(config, %{from: conversation_id}, state) do
    status = if state == :start, do: "on", else: "off"

    with {:ok, chat} <- chat(config, conversation_id),
         {:ok, _} <- call(chat, :post, "/toggle_typing_status", %{"typing_status" => status}),
         do: :ok
  end

  # Post the agent's reply back into the conversation, carrying out any directive in it.
  @impl true
  def deliver(config, conversation_id, text) do
    with {:ok, chat} <- chat(config, conversation_id) do
      {reply, actions} = directives(text)
      act(chat, reply, actions)
    end
  end

  @impl true
  def deliver_file(config, conversation_id, path, caption) do
    with {:ok, chat} <- chat(config, conversation_id) do
      parts = [
        {:message_type, "outgoing"},
        {:content, to_string(caption)},
        {:"attachments[]", {File.stream!(path, 64_000), filename: Path.basename(path)}}
      ]

      done(request(chat, :post, "/messages", form_multipart: parts, receive_timeout: 120_000))
    end
  end

  # --- directives --------------------------------------------------------------------

  # Everything from the first directive on is for the channel: even a malformed one is
  # swallowed rather than shown to the customer.
  defp directives(text) do
    case String.split(text, "[[CHATWOOT_") do
      [reply] -> {reply, %{}}
      [reply | blocks] -> {clean(reply), Enum.reduce(blocks, %{}, &directive/2)}
    end
  end

  defp clean(reply), do: reply |> String.replace(~r/```[a-z]*\s*\z/, "") |> String.trim()

  defp directive(block, actions) do
    case Regex.run(~r/\A([A-Z]+)\]\](.*)\z/s, block) do
      [_, name, body] -> add(actions, name, fields(body))
      nil -> actions
    end
  end

  defp fields(body) do
    {fields, _} =
      body
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "```")))
      |> Enum.reduce({%{}, "text"}, fn line, {fields, key} ->
        case Regex.run(~r/\A(message|reason|text|labels|priority)\s*:\s*(.*)\z/i, line) do
          [_, name, value] -> field(fields, String.downcase(name), value)
          nil -> {append(fields, key, line), key}
        end
      end)

    fields
  end

  # Labels and priority fit on their line, so whatever follows is not read as more of them.
  defp field(fields, name, value) when name in ["labels", "priority"], do: {append(fields, name, value), "rest"}
  defp field(fields, name, value), do: {append(fields, name, value), name}

  defp append(fields, key, value), do: Map.update(fields, key, value, &String.trim(&1 <> "\n" <> value))

  defp add(actions, "HANDOFF", f), do: actions |> Map.put(:handoff, f) |> tags(f)
  defp add(actions, "RESOLVE", f), do: actions |> Map.put(:resolve, f) |> tags(f)
  defp add(actions, "NOTE", f), do: note_action(actions, f["text"] || f["reason"] || f["message"])
  defp add(actions, "LABELS", f), do: tags(actions, %{"labels" => f["labels"] || f["text"]})
  defp add(actions, "PRIORITY", f), do: tags(actions, %{"priority" => f["priority"] || f["text"]})

  defp add(actions, name, _) do
    Logger.warning("[chatwoot] unknown directive CHATWOOT_#{name}; ignored")
    actions
  end

  defp note_action(actions, note) do
    if present(note), do: Map.update(actions, :notes, [note], &(&1 ++ [note])), else: actions
  end

  defp tags(actions, fields) do
    labels = fields["labels"] |> to_string() |> String.split([",", "\n"]) |> Enum.map(&label/1) |> Enum.reject(&(&1 == ""))
    priority = fields["priority"] |> to_string() |> String.trim() |> String.downcase()

    actions = if labels == [], do: actions, else: Map.update(actions, :labels, labels, &Enum.uniq(&1 ++ labels))
    if priority in @priorities, do: Map.put(actions, :priority, priority), else: actions
  end

  defp label(name) do
    name
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/\s+/, "-")
    |> String.replace(~r/[^\p{L}\p{N}_-]/u, "")
    |> String.slice(0, 50)
  end

  # --- carrying them out ---------------------------------------------------------------

  # A handoff wins over a resolve in the same reply: a person is the safer outcome.
  defp act(chat, reply, %{handoff: fields} = actions), do: handoff(chat, notice(chat, reply, fields["message"]), fields["reason"], actions)

  defp act(chat, reply, %{resolve: fields} = actions) do
    sent = say(chat, join(reply, fields["message"]))
    extras(chat, actions, fields["reason"] && "Resolved by the assistant: " <> fields["reason"])

    # A conversation is not closed on a customer who never got the goodbye.
    if sent == :ok, do: resolve(chat), else: sent
  end

  defp act(chat, reply, actions) do
    sent = say(chat, reply)
    extras(chat, actions, nil)
    sent
  end

  # A person who took the conversation meanwhile decides when it is over.
  defp resolve(chat) do
    case status(chat) do
      {:ok, "pending"} -> set_status(chat, "resolved")
      {:ok, _} -> :ok
      error -> error
    end
  end

  # The directive's message, else the configured one, goes along with the reply. The built in
  # sentence is only for a handoff that would otherwise say nothing.
  defp notice(chat, reply, message) do
    join(reply, present(message) || present(chat.config["handoff_message"])) || @default_handoff_message
  end

  defp handoff(chat, notice, reason, actions) do
    case status(chat) do
      {:ok, "open"} ->
        Pepe.Store.delete(:chatwoot_handoff, chat.url)
        :ok

      current ->
        told = tell_once(chat, notice, actions, reason)

        # Unable to tell whether a person already has it, their assignment is left alone.
        if match?({:ok, _}, current), do: assign(chat)

        opened = set_status(chat, "open")
        if opened == :ok, do: Pepe.Store.delete(:chatwoot_handoff, chat.url)
        first_error([told, opened])
    end
  end

  defp tell_once(chat, notice, actions, reason) do
    if Pepe.Store.get(:chatwoot_handoff, chat.url) do
      :ok
    else
      sent = say(chat, notice)
      if sent == :ok, do: Pepe.Store.put(:chatwoot_handoff, chat.url, true, ttl: @notice_ttl)
      prefix = present(chat.config["handoff_note_prefix"]) || @default_note_prefix
      extras(chat, actions, prefix <> " " <> (present(reason) || "-"))
      sent
    end
  end

  # Labels, priority and notes are the team's bookkeeping: a failure is logged and never
  # stops the reply or the change of status.
  defp extras(chat, actions, note) do
    if labels = actions[:labels], do: log(add_labels(chat, labels), "labels")
    if priority = actions[:priority], do: log(set_priority(chat, priority), "priority")
    for text <- List.wrap(note) ++ Map.get(actions, :notes, []), do: log(private_note(chat, text), "private note")
  end

  defp assign(chat) do
    for {key, field} <- [{"handoff_team_id", "team_id"}, {"handoff_assignee_id", "assignee_id"}],
        id = present(to_string(chat.config[key])) do
      log(done(call(chat, :post, "/assignments", %{field => id})), "assignment")
    end
  end

  defp say(_chat, nil), do: :ok

  defp say(chat, text) do
    if present(text), do: done(call(chat, :post, "/messages", %{"content" => text, "message_type" => "outgoing"})), else: :ok
  end

  defp private_note(chat, text),
    do: done(call(chat, :post, "/messages", %{"content" => text, "message_type" => "outgoing", "private" => true}))

  # Chatwoot replaces the whole list, so what is already there is read first.
  defp add_labels(chat, labels) do
    with {:ok, %{"payload" => current}} <- call(chat, :get, "/labels", nil),
         do: done(call(chat, :post, "/labels", %{"labels" => Enum.uniq(current ++ labels)}))
  end

  defp set_priority(chat, priority),
    do: done(call(chat, :post, "/toggle_priority", %{"priority" => if(priority != "none", do: priority)}))

  defp status(chat) do
    case call(chat, :get, "", nil) do
      {:ok, %{"status" => status}} -> {:ok, status}
      {:ok, body} -> {:error, {:unexpected, body}}
      error -> error
    end
  end

  # Success is the status Chatwoot reports afterwards, not the request having been taken.
  defp set_status(chat, wanted, attempts \\ 2) do
    result =
      case call(chat, :post, "/toggle_status", %{"status" => wanted}) do
        {:ok, %{"payload" => %{"current_status" => ^wanted}}} -> :ok
        {:ok, _} -> if status(chat) == {:ok, wanted}, do: :ok, else: {:error, {:status_unchanged, wanted}}
        error -> error
      end

    cond do
      result == :ok -> :ok
      attempts > 1 -> set_status(chat, wanted, attempts - 1)
      true -> result
    end
  end

  # --- the API -------------------------------------------------------------------------

  defp chat(config, conversation_id) do
    pc = provider_config(config)
    base = String.trim_trailing(to_string(pc["base_url"] || ""), "/")
    account_id = pc["account_id"]
    key = Config.interpolate(pc["api_token"])

    cond do
      base == "" -> {:error, :no_base_url}
      is_nil(account_id) -> {:error, :no_account_id}
      is_nil(key) or key == "" -> {:error, :no_api_token}
      true -> {:ok, %{url: "#{base}/api/v1/accounts/#{account_id}/conversations/#{conversation_id}", key: key, config: pc}}
    end
  end

  defp call(chat, method, path, nil), do: request(chat, method, path, [])
  defp call(chat, method, path, body), do: request(chat, method, path, json: body)

  defp request(chat, method, path, opts) do
    opts = Keyword.merge([headers: [{"api_access_token", chat.key}], receive_timeout: 15_000], opts)
    url = chat.url <> path
    response = if method == :get, do: Req.get(url, opts), else: Req.post(url, opts)

    case response do
      {:ok, %{status: s} = reply} when s in 200..299 -> {:ok, Map.get(reply, :body)}
      {:ok, %{status: s} = reply} -> {:error, {:http, s, Map.get(reply, :body)}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp done({:ok, _}), do: :ok
  defp done(error), do: error

  defp log(:ok, _what), do: :ok
  defp log(error, what), do: Logger.warning("[chatwoot] #{what} failed: #{inspect(error)}")

  defp first_error(results), do: Enum.find(results, :ok, &(&1 != :ok))

  # The reply and a directive's own message reach the customer as one message.
  defp join(reply, message) do
    [present(reply), present(message)] |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.join("\n\n") |> present()
  end

  defp present(value) when is_binary(value), do: if(String.trim(value) != "", do: String.trim(value))
  defp present(_), do: nil

  defp provider_config(config), do: config["config"] || %{}
end
