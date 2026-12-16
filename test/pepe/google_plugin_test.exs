defmodule Pepe.GooglePluginTest do
  use ExUnit.Case, async: false
  use Mimic

  @google_env ~w(GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET GOOGLE_REFRESH_TOKEN)
  @token_url "https://oauth2.googleapis.com/token"

  setup do
    {:ok, _} = Application.ensure_all_started(:pepe)

    home = Path.join(System.tmp_dir!(), "pepe_google_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(home, "plugins"))
    prev = Map.new(["PEPE_HOME" | @google_env], &{&1, System.get_env(&1)})
    System.put_env("PEPE_HOME", home)

    {:ok, "google", _} = Pepe.Plugins.install("examples/plugins/google")
    # Force the plugin loader to compile and load the tool modules so direct calls resolve.
    Pepe.Tools.all()
    System.put_env("GOOGLE_CLIENT_ID", "id")
    System.put_env("GOOGLE_CLIENT_SECRET", "secret")
    System.put_env("GOOGLE_REFRESH_TOKEN", "refresh")

    on_exit(fn ->
      Enum.each(prev, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)

      File.rm_rf(home)
    end)

    :ok
  end

  test "the Google tools register themselves through the plugin loader" do
    names = Pepe.Tools.all() |> Enum.map(& &1.name())

    for tool <- ~w(gcal_upcoming gcal_create_event gmail_search gmail_read gmail_send gmail_reply
                   gmail_organize gmail_spam gmail_trash gmail_claim) do
      assert tool in names
    end
  end

  test "an agent acts on the mailbox it was given, with that mailbox's own token" do
    :ok = Pepe.Plugins.Accounts.put("google", "sales", %{"refresh_token" => "sales-refresh"})
    Pepe.Config.put_agent(%Pepe.Config.Agent{name: "seller", tools: ["gmail_send"]})
    Pepe.Config.allow_account("seller", "google", "sales")
    ctx = %{agent: Pepe.Config.get_agent("seller")}
    parent = self()

    Mimic.stub(Req, :post, fn
      @token_url, opts ->
        send(parent, {:refreshed, opts[:form]["refresh_token"]})
        {:ok, %{status: 200, body: %{"access_token" => "tok"}}}

      _url, _opts ->
        {:ok, %{status: 200, body: %{"id" => "sent"}}}
    end)

    args = %{"to" => "a@x.com", "subject" => "s", "body" => "b"}

    assert {:ok, _} = Pepe.Plugins.GmailSend.run(Map.put(args, "account", "sales"), ctx)
    assert_received {:refreshed, "sales-refresh"}

    assert {:ok, _} = Pepe.Plugins.GmailSend.run(args, ctx)
    assert_received {:refreshed, "refresh"}

    assert [%{"function" => %{"parameters" => %{"properties" => %{"account" => %{"enum" => ["default", "sales"]}}}}}] =
             Pepe.Tools.specs(["gmail_send"], ctx)
  end

  test "an account an agent was not given is refused before anything is asked of Google" do
    :ok = Pepe.Plugins.Accounts.put("google", "sales", %{"refresh_token" => "sales-refresh"})
    Mimic.reject(&Req.post/2)

    args = %{"to" => "a@x.com", "subject" => "s", "body" => "b", "account" => "sales"}
    assert {:error, message} = Pepe.Plugins.GmailSend.run(args, %{})
    assert message =~ "no google account"

    [spec] = Pepe.Tools.specs(["gmail_send"], %{})
    refute Map.has_key?(spec["function"]["parameters"]["properties"], "account")
  end

  test "an account without its own refresh token never falls back to the default mailbox" do
    :ok = Pepe.Plugins.Accounts.put("google", "half", %{"client_id" => "other"})
    Pepe.Config.put_agent(%Pepe.Config.Agent{name: "seller", tools: ["gmail_send"]})
    Pepe.Config.allow_account("seller", "google", "half")
    Mimic.reject(&Req.post/2)

    args = %{"to" => "a@x.com", "subject" => "s", "body" => "b", "account" => "half"}
    assert {:error, message} = Pepe.Plugins.GmailSend.run(args, %{agent: Pepe.Config.get_agent("seller")})
    assert message =~ "incomplete"
  end

  test "tools that return text a stranger wrote say so" do
    for tool <- ~w(gcal_upcoming gmail_search gmail_read) do
      assert Pepe.Tools.outside_content?(tool)
    end

    refute Pepe.Tools.outside_content?("gmail_reply")
  end

  test "gmail_read returns the body of a nested multipart message and names attachments" do
    stub_gmail(%{
      "/messages/m1" => %{
        "id" => "m1",
        "threadId" => "t1",
        "payload" => %{
          "mimeType" => "multipart/mixed",
          "headers" => [%{"name" => "From", "value" => "ana@x.com"}],
          "parts" => [
            %{"mimeType" => "multipart/alternative", "parts" => [part("text/html", "<p>Hello&nbsp;<b>there</b></p>")]},
            %{"mimeType" => "application/pdf", "filename" => "quote.pdf", "body" => %{"attachmentId" => "a"}}
          ]
        }
      }
    })

    assert {:ok, out} = Pepe.Plugins.GmailRead.run(%{"message_id" => "m1"}, %{})
    assert Pepe.Security.ExternalContent.marked?(out)
    assert out =~ "From: ana@x.com"
    assert out =~ "Hello there"
    refute out =~ "<b>"
    assert out =~ "quote.pdf"
  end

  # These two go through the real Req, with only the network swapped out, so the query
  # string is actually encoded. Stubbing Req.get would hide an unencodable parameter.
  test "gmail_search asks for each metadata header and lists id, thread, sender, subject and date" do
    headers = [{"From", "ana@x.com"}, {"Subject", "Testando"}, {"Date", "Wed, 2 Dec 2026"}]

    fake_network(%{
      "/messages" => %{"messages" => [%{"id" => "m1"}]},
      "/messages/m1" => %{
        "id" => "m1",
        "threadId" => "t1",
        "payload" => %{"headers" => Enum.map(headers, fn {n, v} -> %{"name" => n, "value" => v} end)}
      }
    })

    assert {:ok, out} = Pepe.Plugins.GmailSearch.run(%{"query" => "Testando"}, %{})
    for text <- ["id=m1", "thread=t1", "ana@x.com", "Testando", "2 Dec 2026"], do: assert(out =~ text)

    assert_received {:query, "/messages/m1", query}
    assert query == "format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=Date"
  end

  test "gmail_reply can fetch the thread headers it needs" do
    fake_network(thread([received("m1", "Hi")]))

    assert {:ok, _} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Hello"}, %{})
    assert_received {:query, "/threads/t1", query}
    assert query =~ "metadataHeaders=From&metadataHeaders=Reply-To"
  end

  test "an id that is not a plain id never reaches the API" do
    reject(&Req.get/2)
    # Only the token request may go out.
    Mimic.stub(Req, :post, fn @token_url, _opts -> token_response() end)

    assert {:error, msg} = Pepe.Plugins.GmailRead.run(%{"message_id" => "../drafts"}, %{})
    assert msg =~ "invalid message id"

    assert {:error, _} = Pepe.Plugins.GmailTrash.run(%{"message_id" => "a/b", "action" => "trash"}, %{})

    assert {:error, _} =
             Pepe.Plugins.GmailOrganize.run(%{"message_ids" => ["ok", "n?o"], "action" => "archive"}, %{})
  end

  test "gmail_reply answers in the same thread with the reply headers" do
    stub_gmail(thread([received("m1", "Orçamento\r\nBcc: evil@x.com")]))

    assert {:ok, msg} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Hi"}, %{})
    refute msg =~ "ana@x.com"

    assert_received {:post, "/messages/send", %{"threadId" => "t1", "raw" => raw}}
    mail = Base.url_decode64!(raw, padding: false)
    assert mail =~ "To: ana@x.com"
    assert mail =~ "In-Reply-To: <m1@x.com>"
    assert mail =~ "Subject: =?UTF-8?B?"
    refute mail =~ "\nBcc:"
  end

  test "gmail_reply refuses to answer the same email twice" do
    stub_gmail(thread([received("m1", "Hi"), %{"id" => "m2", "labelIds" => ["SENT"]}]))

    assert {:error, msg} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Again"}, %{})
    assert msg =~ "already answered"
    refute_received {:post, "/messages/send", _}
  end

  test "gmail_read keeps every inline part of a mixed message, one of each alternative" do
    alternative = %{
      "mimeType" => "multipart/alternative",
      "parts" => [part("text/html", "<p>Order html</p>"), part("text/plain", "Order confirmed")]
    }

    payload = %{"mimeType" => "multipart/mixed", "parts" => [alternative, part("text/plain", "Delivery on Friday")]}
    stub_gmail(%{"/messages/m1" => %{"id" => "m1", "payload" => payload}})

    assert {:ok, out} = Pepe.Plugins.GmailRead.run(%{"message_id" => "m1"}, %{})
    assert out =~ "Order confirmed\n\nDelivery on Friday"
    refute out =~ "Order html"
  end

  test "gmail_reply still answers an email when the reply in the thread was to a later one" do
    messages = [received("m1", "Hi"), received("m2", "Also"), sent("m3", "<m2@x.com>")]
    stub_gmail(thread(messages))

    assert {:ok, _} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Hello"}, %{})
    assert_received {:post, "/messages/send", _}
  end

  test "gmail_reply sees its own reply by In-Reply-To, or by the last id in References" do
    references = %{"name" => "References", "value" => "<m0@x.com>\r\n <m1@x.com> (sent from desktop)"}
    by_references = put_in(sent("m3", nil), ["payload", "headers"], [references])

    for reply <- [sent("m3", "<m1@x.com>"), by_references] do
      stub_gmail(thread([received("m1", "Hi"), received("m2", "Also"), reply]))

      assert {:error, msg} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Again"}, %{})
      assert msg =~ "already answered"
    end

    refute_received {:post, "/messages/send", _}
  end

  test "gmail_reply holds back when a later sent message does not say what it answers" do
    stub_gmail(thread([received("m1", "Hi"), sent("m3", nil)]))

    assert {:error, msg} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Again"}, %{})
    assert msg =~ "cannot tell"
    refute_received {:post, "/messages/send", _}
  end

  test "gmail_read falls back to the HTML when the plain text part is empty" do
    payload = %{"mimeType" => "multipart/alternative", "parts" => [part("text/plain", "\r\n"), part("text/html", "<p>Real</p>")]}
    stub_gmail(%{"/messages/m1" => %{"id" => "m1", "payload" => payload}})

    assert {:ok, out} = Pepe.Plugins.GmailRead.run(%{"message_id" => "m1"}, %{})
    assert out =~ "Real"
  end

  test "gmail_reply sends nothing without a conversation id or a Message-ID" do
    stub_gmail(%{"/messages/m1" => %{"id" => "m1"}})
    assert {:error, msg} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Hi"}, %{})
    assert msg =~ "conversation id"

    bare = put_in(received("m1", "Hi"), ["payload", "headers"], [%{"name" => "From", "value" => "ana@x.com"}])
    stub_gmail(thread([bare]))
    assert {:error, msg} = Pepe.Plugins.GmailReply.run(%{"message_id" => "m1", "body" => "Hi"}, %{})
    assert msg =~ "Message-ID"
    refute_received {:post, _, _}
  end

  test "gmail_organize refuses more messages than Gmail takes in one call" do
    stub_gmail(%{})
    args = %{"message_ids" => Enum.map(1..1001, &"m#{&1}"), "action" => "archive"}

    assert {:error, msg} = Pepe.Plugins.GmailOrganize.run(args, %{})
    assert msg =~ "1000"
    refute_received {:post, _, _}
  end

  test "gmail_organize archives, and creates a missing label before applying it" do
    stub_gmail(%{"/labels" => %{"labels" => []}})

    assert {:ok, _} = Pepe.Plugins.GmailOrganize.run(%{"message_ids" => ["m1"], "action" => "archive"}, %{})
    assert_received {:post, "/messages/batchModify", %{"removeLabelIds" => ["INBOX"]}}

    args = %{"message_ids" => ["m1"], "action" => "add_label", "label" => "opt-out"}
    assert {:ok, _} = Pepe.Plugins.GmailOrganize.run(args, %{})
    assert_received {:post, "/labels", %{"name" => "opt-out"}}
    assert_received {:post, "/messages/batchModify", %{"addLabelIds" => ["new"]}}
  end

  test "gmail_organize cannot reach spam or trash through a label" do
    stub_gmail(%{"/labels" => %{"labels" => [%{"id" => "SPAM", "name" => "SPAM", "type" => "system"}]}})

    for label <- ~w(SPAM spam TRASH) do
      args = %{"message_ids" => ["m1"], "action" => "add_label", "label" => label}
      assert {:error, _} = Pepe.Plugins.GmailOrganize.run(args, %{})
    end

    refute_received {:post, _, _}
  end

  test "gmail_spam only marks with one of the accepted reasons" do
    stub_gmail(%{})

    args = %{"message_id" => "m1", "action" => "mark"}
    assert {:error, _} = Pepe.Plugins.GmailSpam.run(args, %{})
    assert {:error, _} = Pepe.Plugins.GmailSpam.run(Map.put(args, "reason", "not_interested"), %{})
    refute_received {:post, _, _}

    assert {:ok, _} = Pepe.Plugins.GmailSpam.run(Map.put(args, "reason", "malicious"), %{})
    assert_received {:post, "/messages/batchModify", %{"addLabelIds" => ["SPAM"]}}
  end

  test "gmail_trash moves to trash and restores, with no permanent delete" do
    stub_gmail(%{})

    assert {:ok, _} = Pepe.Plugins.GmailTrash.run(%{"message_id" => "m1", "action" => "trash"}, %{})
    assert {:ok, _} = Pepe.Plugins.GmailTrash.run(%{"message_id" => "m1", "action" => "restore"}, %{})
    assert_received {:post, "/messages/m1/trash", _}
    assert_received {:post, "/messages/m1/untrash", _}
    assert {:error, _} = Pepe.Plugins.GmailTrash.run(%{"message_id" => "m1", "action" => "delete"}, %{})
  end

  test "gmail_claim hands an email to one run only, and never again once done" do
    {id, claim} = claimable()

    lease = lease!(claim)
    assert {:error, busy} = claim.("claim", nil)
    assert busy =~ "another run"

    assert {:ok, _} = claim.("release", lease)
    assert {:ok, _} = claim.("done", lease!(claim))
    assert_received {:post, "/messages/batchModify", %{"addLabelIds" => ["L1"]}}

    stub_gmail(%{"/messages/#{id}" => %{"id" => id, "labelIds" => ["L1"]}, "/labels" => labels()})
    assert {:error, done} = claim.("claim", nil)
    assert done =~ "already processed"
  end

  test "gmail_claim lets only the holder of the current lease finish or release it" do
    {id, claim} = claimable()
    old = lease!(claim)
    # The first run's lease runs out and another run takes the message.
    Pepe.Store.delete(:gmail_claim, id)
    current = lease!(claim)

    for action <- ["done", "release"] do
      assert {:error, msg} = claim.(action, old)
      assert msg =~ "belongs to another run"
      assert {:error, _} = claim.(action, nil)
    end

    refute_received {:post, _, _}
    assert {:ok, _} = claim.("release", current)
  end

  test "gmail_claim does not report a claim the store failed to keep" do
    {_id, claim} = claimable()
    Mimic.stub(Pepe.Store, :put, fn _, _, _, _ -> :ok end)

    assert {:error, msg} = claim.("claim", nil)
    assert msg =~ "could not record"
  end

  test "gmail_send posts a base64url RFC822 message with the minted bearer token" do
    stub_send()

    assert {:ok, msg} =
             Pepe.Plugins.GmailSend.run(%{"to" => "a@b.com", "subject" => "Hi", "body" => "Yo"}, %{})

    assert msg =~ "m1"
    assert_received {:req, "https://gmail.googleapis.com/gmail/v1/users/me/messages/send", opts}
    assert opts[:auth] == {:bearer, "tok"}

    decoded = Base.url_decode64!(opts[:json]["raw"], padding: false)
    assert decoded =~ "To: a@b.com"
    assert decoded =~ "Subject: Hi"
    assert decoded =~ "Yo"
  end

  test "gcal_upcoming formats events from the Calendar API" do
    Mimic.stub(Req, :post, fn @token_url, _opts -> token_response() end)

    Mimic.stub(Req, :get, fn _url, _opts ->
      {:ok,
       %{
         status: 200,
         body: %{"items" => [%{"summary" => "Standup", "start" => %{"dateTime" => "2026-07-10T09:00:00Z"}}]}
       }}
    end)

    assert {:ok, out} = Pepe.Plugins.GCalUpcoming.run(%{"max" => 5}, %{})
    assert out =~ "Standup"
    assert out =~ "2026-07-10T09:00:00Z"
  end

  test "a tool reports a clear error when Google is not configured" do
    Enum.each(@google_env, &System.delete_env/1)

    assert {:error, msg} = Pepe.Plugins.GmailSend.run(%{"to" => "a@b", "subject" => "s", "body" => "b"}, %{})
    assert msg =~ "not configured"
  end

  test "the credentials come from the dashboard plugin config, and an old access token there is ignored" do
    Enum.each(@google_env, &System.delete_env/1)

    Pepe.Config.put_plugin_config("google", %{
      "access_token" => "stale",
      "client_id" => "cfgid",
      "client_secret" => "cfgsecret",
      "refresh_token" => "cfgrefresh"
    })

    stub_send()

    assert {:ok, _} = Pepe.Plugins.GmailSend.run(%{"to" => "a@b", "subject" => "s", "body" => "b"}, %{})
    assert_received {:token, %{"client_id" => "cfgid", "refresh_token" => "cfgrefresh"}}
    assert_received {:req, _url, opts}
    assert opts[:auth] == {:bearer, "tok"}
  end

  test "the plugin exposes its config schema from the manifest" do
    keys = Pepe.Plugins.config_schema("google") |> Enum.map(& &1["key"])
    assert keys == ~w(client_id client_secret refresh_token)
  end

  defp token_response, do: {:ok, %{status: 200, body: %{"access_token" => "tok"}}}

  defp stub_send do
    parent = self()

    Mimic.stub(Req, :post, fn
      @token_url, opts ->
        send(parent, {:token, opts[:form]})
        token_response()

      url, opts ->
        send(parent, {:req, url, opts})
        {:ok, %{status: 200, body: %{"id" => "m1"}}}
    end)
  end

  @gmail "https://gmail.googleapis.com/gmail/v1/users/me"

  # GETs answer from `responses` (path => body); POSTs are reported to the test.
  defp stub_gmail(responses) do
    parent = self()

    Mimic.stub(Req, :get, fn @gmail <> path, _opts ->
      {:ok, %{status: 200, body: Map.fetch!(responses, path)}}
    end)

    Mimic.stub(Req, :post, fn
      @token_url, _opts ->
        token_response()

      @gmail <> path, opts ->
        send(parent, {:post, path, opts[:json]})
        {:ok, %{status: 200, body: %{"id" => "new"}}}
    end)
  end

  defp fake_network(responses) do
    stub_gmail(%{})
    parent = self()

    Mimic.stub(Req, :get, fn url, opts ->
      adapter = fn request ->
        "/gmail/v1/users/me" <> path = request.url.path
        send(parent, {:query, path, request.url.query})
        {request, Req.Response.new(status: 200, body: Map.fetch!(responses, path))}
      end

      Mimic.call_original(Req, :get, [url, Keyword.put(opts, :adapter, adapter)])
    end)
  end

  defp part(mime, text), do: %{"mimeType" => mime, "body" => %{"data" => Base.url_encode64(text)}}

  defp received(id, subject) do
    headers = [{"From", "ana@x.com"}, {"Subject", subject}, {"Message-ID", "<#{id}@x.com>"}]

    %{
      "id" => id,
      "threadId" => "t1",
      "labelIds" => ["INBOX"],
      "payload" => %{"headers" => Enum.map(headers, fn {n, v} -> %{"name" => n, "value" => v} end)}
    }
  end

  defp sent(id, in_reply_to) do
    headers = if in_reply_to, do: [%{"name" => "In-Reply-To", "value" => in_reply_to}], else: []
    %{"id" => id, "threadId" => "t1", "labelIds" => ["SENT"], "payload" => %{"headers" => headers}}
  end

  defp labels, do: %{"labels" => [%{"id" => "L1", "name" => "pepe-processed", "type" => "user"}]}

  defp claimable do
    id = "m#{System.unique_integer([:positive])}"
    stub_gmail(%{"/messages/#{id}" => %{"id" => id, "labelIds" => []}, "/labels" => labels()})

    claim = fn action, lease ->
      args = %{"message_id" => id, "action" => action}
      Pepe.Plugins.GmailClaim.run(if(lease, do: Map.put(args, "lease", lease), else: args), %{})
    end

    {id, claim}
  end

  defp lease!(claim) do
    assert {:ok, out} = claim.("claim", nil)
    [_, lease] = String.split(out, "Lease: ")
    lease
  end

  defp thread([first | _] = messages),
    do: %{"/messages/#{first["id"]}" => first, "/threads/t1" => %{"messages" => messages}}

  describe "google_connect" do
    alias Pepe.Plugins.Google.Connect

    setup do
      Pepe.Config.put_agent(%Pepe.Config.Agent{name: "setup", tools: ["google_connect"]})
      {:ok, ctx: %{agent: Pepe.Config.get_agent("setup")}}
    end

    test "start gives the link to approve, with offline access and the client id", %{ctx: ctx} do
      assert {:ok, msg} = Pepe.Plugins.GoogleConnect.run(%{"action" => "start"}, ctx)
      assert msg =~ "https://accounts.google.com/o/oauth2/v2/auth?"
      assert msg =~ "client_id=id"
      assert msg =~ "access_type=offline"
      assert msg =~ "prompt=consent"
      assert msg =~ "gmail.modify"
      refute msg =~ "secret"
    end

    test "finish trades the pasted address for a token and saves it without showing it", %{ctx: ctx} do
      parent = self()

      Mimic.stub(Req, :post, fn @token_url, opts ->
        send(parent, {:exchanged, opts[:form]})

        {:ok,
         %{
           status: 200,
           body: %{
             "refresh_token" => "new-refresh",
             "scope" => "https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/gmail.modify"
           }
         }}
      end)

      pasted = "http://localhost/?state=default&code=4%2F0AbCd&scope=email"
      assert {:ok, msg} = Pepe.Plugins.GoogleConnect.run(%{"action" => "finish", "redirect_url" => pasted}, ctx)
      refute msg =~ "new-refresh"

      assert msg =~ "Gmail and Calendar tools can be used"
      assert_received {:exchanged, %{"code" => "4/0AbCd", "client_secret" => "secret", "grant_type" => "authorization_code"}}
      assert Pepe.Plugins.config("google", "refresh_token") == "new-refresh"
    end

    test "finish saves into a named mailbox the agent was given", %{ctx: _} do
      :ok = Pepe.Plugins.Accounts.put("google", "sales", %{"refresh_token" => "old"})
      Pepe.Config.put_agent(%Pepe.Config.Agent{name: "seller", tools: ["google_connect"]})
      Pepe.Config.allow_account("seller", "google", "sales")
      ctx = %{agent: Pepe.Config.get_agent("seller")}

      Mimic.stub(Req, :post, fn @token_url, _ ->
        {:ok, %{status: 200, body: %{"refresh_token" => "sales-new", "scope" => "calendar gmail"}}}
      end)

      args = %{"action" => "finish", "account" => "sales", "redirect_url" => "http://localhost/?code=4%2Fx"}
      assert {:ok, _} = Pepe.Plugins.GoogleConnect.run(args, ctx)
      assert Pepe.Plugins.account_config("google", "sales", "refresh_token") == "sales-new"
    end

    test "a narrower grant is saved and says which service is missing", %{ctx: ctx} do
      Mimic.stub(Req, :post, fn @token_url, _ ->
        {:ok, %{status: 200, body: %{"refresh_token" => "cal-only", "scope" => "https://www.googleapis.com/auth/calendar"}}}
      end)

      args = %{"action" => "finish", "redirect_url" => "http://localhost/?code=4%2Fx"}
      assert {:ok, msg} = Pepe.Plugins.GoogleConnect.run(args, ctx)
      assert msg =~ "only Calendar"
      assert msg =~ "Gmail tools will fail"
      assert Pepe.Plugins.config("google", "refresh_token") == "cal-only"
    end

    test "connecting the default mailbox keeps the named ones", %{ctx: ctx} do
      :ok = Pepe.Plugins.Accounts.put("google", "sales", %{"refresh_token" => "sales-token"})
      Mimic.stub(Req, :post, fn @token_url, _ -> {:ok, %{status: 200, body: %{"refresh_token" => "d", "scope" => "calendar gmail"}}} end)

      assert {:ok, _} = Pepe.Plugins.GoogleConnect.run(%{"action" => "finish", "redirect_url" => "http://localhost/?code=4%2Fx"}, ctx)
      assert Pepe.Plugins.account_config("google", "sales", "refresh_token") == "sales-token"
    end

    test "a refused or reused code says what to do", %{ctx: ctx} do
      Mimic.stub(Req, :post, fn @token_url, _ -> {:ok, %{status: 400, body: %{"error" => "invalid_grant"}}} end)
      args = %{"action" => "finish", "redirect_url" => "http://localhost/?code=4%2Fold"}
      assert {:error, msg} = Pepe.Plugins.GoogleConnect.run(args, ctx)
      assert msg =~ "start again"
    end

    test "without the OAuth client it says what to set up first", %{ctx: ctx} do
      System.delete_env("GOOGLE_CLIENT_ID")
      assert {:error, msg} = Pepe.Plugins.GoogleConnect.run(%{"action" => "start"}, ctx)
      assert msg =~ "Desktop app"
    end

    test "code_from takes the address, the bare code, and explains the rest" do
      assert Connect.code_from("http://localhost/?code=4%2Fabc&scope=x") == {:ok, "4/abc"}
      assert Connect.code_from("  4/abc ") == {:ok, "4/abc"}
      assert {:error, denied} = Connect.code_from("http://localhost/?error=access_denied")
      assert denied =~ "Allow"
      assert {:error, _} = Connect.code_from("hello")
    end
  end
end
