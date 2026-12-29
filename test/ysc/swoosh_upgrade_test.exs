defmodule Ysc.SwooshUpgradeTest do
  @moduledoc """
  Guards the swoosh 1.31.1 → 1.32.0 upgrade.

  1.32.0 adds `Swoosh.Adapters.AmazonSESV2` (SES API v2 `SendEmail`) plus
  SMTP.com, Sequenzy, and Teneo adapters. AmazonSES and ExAwsAmazonSES
  stay on the Query API. We keep `Swoosh.Adapters.AmazonSES` in
  `config/runtime.exs` (we do not use v2-only features such as
  subscription management or `:list_management_options`). extras: none.

  Inline-attachment `cid` is now preferred over filename on SendGrid,
  Mailgun, Mandrill, and similar API adapters. We do not call
  `Swoosh.Email.attachment/2` or `Swoosh.Attachment.new/2`.

  ASCII domains in addresses are no longer sent through `:idna`
  (`"Jane Doe <jane@example.com>"` used to make `deliver/2` exit). We
  `from({from_name(), from_email()})` with ASCII YSC domains.

  1.31.1 still applies: AmazonSES `deliver/2` returns `{:error, reason}`
  for control characters in addresses and header names
  (GHSA-qvfg-97fv-4gh6). 1.31.0 AmazonSES malformed-address
  `{:error, {type, message}}` remains. 1.30.0 still allows IDNA 8.x.
  """
  use ExUnit.Case, async: true

  import Swoosh.TestAssertions

  alias Ysc.Mailer

  @mix_exs Path.expand("../../mix.exs", __DIR__)
  @mix_lock Path.expand("../../mix.lock", __DIR__)
  @runtime Path.expand("../../config/runtime.exs", __DIR__)
  @changelog Path.expand("../../deps/swoosh/CHANGELOG.md", __DIR__)
  @amazon_ses Path.expand(
                "../../deps/swoosh/lib/swoosh/adapters/amazon_ses.ex",
                __DIR__
              )
  @amazon_ses_v2 Path.expand(
                   "../../deps/swoosh/lib/swoosh/adapters/amazon_ses_v2.ex",
                   __DIR__
                 )
  @sendgrid Path.expand(
              "../../deps/swoosh/lib/swoosh/adapters/sendgrid.ex",
              __DIR__
            )
  @mailgun Path.expand(
             "../../deps/swoosh/lib/swoosh/adapters/mailgun.ex",
             __DIR__
           )
  @render Path.expand(
            "../../deps/swoosh/lib/swoosh/email/render.ex",
            __DIR__
          )
  @lib Path.expand("../../lib", __DIR__)

  setup_all do
    {:module, Swoosh.Email} = Code.ensure_loaded(Swoosh.Email)
    {:module, Swoosh.Mailer} = Code.ensure_loaded(Swoosh.Mailer)

    {:module, Swoosh.Adapters.AmazonSES} =
      Code.ensure_loaded(Swoosh.Adapters.AmazonSES)

    {:module, Swoosh.Adapters.AmazonSESV2} =
      Code.ensure_loaded(Swoosh.Adapters.AmazonSESV2)

    :ok
  end

  describe "1.32.0 Hex lock and public APIs" do
    test "locks the Hex package to 1.32.0" do
      assert to_string(Application.spec(:swoosh, :vsn)) == "1.32.0"
    end

    test "mix.exs pins the 1.32.0 floor" do
      mix_exs = File.read!(@mix_exs)
      assert mix_exs =~ ~s({:swoosh, "~> 1.32.0"})
      refute mix_exs =~ ~s({:swoosh, "~> 1.31.1"})
    end

    test "companion lock is 1.32.0 with no extras" do
      lock = File.read!(@mix_lock)
      assert lock =~ ~s|"swoosh": {:hex, :swoosh, "1.32.0"|
      refute lock =~ ~s|"swoosh": {:hex, :swoosh, "1.31.1"|
      assert lock =~ ~s|"idna": {:hex, :idna, "8.0.0"|
      assert lock =~ ~s|"jason": {:hex, :jason, "1.4.5"|
      assert lock =~ ~s|"mime": {:hex, :mime, "2.0.7"|
      assert lock =~ ~s|"telemetry": {:hex, :telemetry, "1.4.3"|
      assert lock =~ ~s|"gen_smtp": {:hex, :gen_smtp, "1.3.0"|
      assert lock =~ ~s|"finch": {:hex, :finch, "0.25.0"|
      assert lock =~ ~s|"hackney": {:hex, :hackney, "4.15.1"|
    end

    test "changelog heading is 1.32.0 with the tree emoji" do
      changelog = File.read!(@changelog)
      assert changelog =~ "## 1.32.0 🎄"
      refute changelog =~ "## [1.32.0]"
    end

    test "Email, Mailer, and AmazonSES APIs we use still exist" do
      assert {:module, _} = Code.ensure_loaded(Swoosh.Email)
      assert function_exported?(Swoosh.Email, :new, 0)
      assert function_exported?(Swoosh.Email, :to, 2)
      assert function_exported?(Swoosh.Email, :from, 2)
      assert function_exported?(Swoosh.Email, :cc, 2)
      assert function_exported?(Swoosh.Email, :subject, 2)
      assert function_exported?(Swoosh.Email, :html_body, 2)
      assert function_exported?(Swoosh.Email, :text_body, 2)
      assert function_exported?(Swoosh.Email, :put_provider_option, 3)
      assert {:module, _} = Code.ensure_loaded(Swoosh.Adapters.AmazonSES)
      assert function_exported?(Swoosh.Adapters.AmazonSES, :deliver, 2)
      {:module, Mailer} = Code.ensure_loaded(Mailer)
      # `use Swoosh.Mailer` defines deliver/2 with a default config;
      # `Mailer.deliver(email)` still compiles to that /2 head.
      assert function_exported?(Mailer, :deliver, 2)
    end
  end

  describe "1.32.0 unused adapters" do
    test "AmazonSESV2 is additive and not our production mailer" do
      assert File.exists?(@amazon_ses_v2)
      assert function_exported?(Swoosh.Adapters.AmazonSESV2, :deliver, 2)

      runtime = File.read!(@runtime)
      assert runtime =~ "adapter: Swoosh.Adapters.AmazonSES"
      refute runtime =~ "Swoosh.Adapters.AmazonSESV2"
      refute runtime =~ "Swoosh.Adapters.SMTPCom"
      refute runtime =~ "Swoosh.Adapters.Sequenzy"
      refute runtime =~ "Swoosh.Adapters.Teneo"

      lib_files =
        Path.wildcard(Path.join(@lib, "**/*.{ex,exs,heex}"))

      refute Enum.any?(lib_files, fn path ->
               File.read!(path) =~ "Swoosh.Adapters.AmazonSESV2"
             end)
    end

    test "SMTP.com, Sequenzy, and Teneo adapters exist and are unused" do
      {:module, Swoosh.Adapters.SMTPCom} =
        Code.ensure_loaded(Swoosh.Adapters.SMTPCom)

      {:module, Swoosh.Adapters.Sequenzy} =
        Code.ensure_loaded(Swoosh.Adapters.Sequenzy)

      {:module, Swoosh.Adapters.Teneo} =
        Code.ensure_loaded(Swoosh.Adapters.Teneo)

      assert function_exported?(Swoosh.Adapters.SMTPCom, :deliver, 2)
      assert function_exported?(Swoosh.Adapters.Sequenzy, :deliver, 2)
      assert function_exported?(Swoosh.Adapters.Teneo, :deliver, 2)
    end

    test "Test adapter fail_next_delivery/2 from 1.31.0 still exists" do
      {:module, Swoosh.Adapters.Test} =
        Code.ensure_loaded(Swoosh.Adapters.Test)

      assert function_exported?(Swoosh.Adapters.Test, :fail_next_delivery, 1)
      assert function_exported?(Swoosh.Adapters.Test, :fail_next_delivery, 2)
    end
  end

  describe "1.32.0 inline attachment cid (unused adapters)" do
    test "SendGrid and Mailgun prefer cid over filename for inline parts" do
      sendgrid = File.read!(@sendgrid)
      mailgun = File.read!(@mailgun)

      assert sendgrid =~
               "content_id: attachment.cid || attachment.filename"

      assert mailgun =~
               "defp attachment_name(%{type: :inline} = attachment), do: attachment.cid || attachment.filename"
    end

    test "app email code does not attach files or set cid" do
      email_sources =
        Enum.map_join(
          [
            Path.expand("../../lib/ysc/messages.ex", __DIR__),
            Path.expand("../../lib/ysc/newsletter.ex", __DIR__),
            Path.expand("../../lib/ysc/mailer.ex", __DIR__),
            Path.expand("../../lib/ysc_web/emails/notifier.ex", __DIR__)
          ],
          "\n",
          &File.read!/1
        )

      refute email_sources =~ "Swoosh.Email.attachment"
      refute email_sources =~ "Swoosh.Attachment"
    end
  end

  describe "AmazonSES SES options we use" do
    test "still maps configuration_set_name and name/value tags" do
      source = File.read!(@amazon_ses)
      assert source =~ "|> prepare_configuration_set_name(email)"
      assert source =~ "|> prepare_tags(email)"

      assert source =~
               "defp prepare_configuration_set_name(body, %{provider_options: %{configuration_set_name: name}}) do"

      assert source =~ ~s[Map.put(body, "ConfigurationSetName", name)]

      assert source =~
               ~S[{"Tags.member.#{index}.Name", name}, {"Tags.member.#{index}.Value", value}]
    end
  end

  describe "1.32.0 ASCII domain addresses" do
    test "render_recipient keeps ASCII domains without calling idna" do
      render = File.read!(@render)

      assert render =~ ":idna exits on ASCII text that is fine here"
      assert render =~ "[\\x20-\\x7E]"

      assert Swoosh.Email.Render.render_recipient(
               {"Jane Doe", "jane@example.com"}
             ) ==
               ~s("Jane Doe" <jane@example.com>)

      assert Swoosh.Email.Render.render_recipient({"", "jane@example.com "}) ==
               "jane@example.com "

      assert Swoosh.Email.Render.render_recipient({"", "jane@[192.0.2.1]"}) ==
               "jane@[192.0.2.1]"
    end
  end

  describe "Mailer.deliver/1 with Test adapter" do
    test "still delivers to, from, cc, and SES provider options" do
      email =
        Swoosh.Email.new()
        |> Swoosh.Email.to({"Ada Lovelace", "ada@ysc.org"})
        |> Swoosh.Email.from({"YSC", "noreply@ysc.org"})
        |> Swoosh.Email.cc("cc@ysc.org")
        |> Swoosh.Email.subject("Swoosh 1.32.0")
        |> Swoosh.Email.html_body("<p>hello</p>")
        |> Swoosh.Email.text_body("hello")
        |> Swoosh.Email.put_provider_option(
          :configuration_set_name,
          "ysc-tracking"
        )
        |> Swoosh.Email.put_provider_option(:tags, [
          %{name: "env", value: "test"}
        ])

      assert {:ok, _metadata} = Mailer.deliver(email)

      assert_email_sent(fn sent ->
        assert sent.to == [{"Ada Lovelace", "ada@ysc.org"}]
        assert sent.from == {"YSC", "noreply@ysc.org"}
        assert sent.cc == [{"", "cc@ysc.org"}]
        assert sent.subject == "Swoosh 1.32.0"
        assert sent.html_body == "<p>hello</p>"
        assert sent.text_body == "hello"
        assert sent.provider_options.configuration_set_name == "ysc-tracking"
        assert sent.provider_options.tags == [%{name: "env", value: "test"}]
      end)
    end
  end
end
