defmodule Ysc.Bookings.WaiverDocument do
  @moduledoc """
  The canonical property waiver document: the one text that the kiosk, the
  pre-arrival signing page and the stored `waiver_versions` all agree on.

  The document is composed from the same property info the kiosk already
  fetches (`GET /api/v1/mobile/properties/:property/info`), and it is
  byte-for-byte what `lib/waiver.ts` in the kiosk app builds from that
  response: electronic-consent notice, then every rules tab, then the liability
  release, then the guardian addendum. `sha256` is the lowercase hex SHA-256 of
  `text` (UTF-8), so a signature made on a phone before arrival has exactly the
  same `WaiverVersion` as one made on the kiosk, and
  `Ysc.Bookings.find_waiver_coverage/3` treats them alike.

  Any edit to the rules content, the property name or the wording below changes
  the hash and makes everyone re-sign on their next visit, so batch edits.

  > #### Draft wording {: .warning}
  > The consent, release and guardian text is a plain-language **draft** that
  > still needs review by a California attorney and the club's insurance broker
  > (see the kiosk's `docs/COMPLIANCE.md`). Bump `@version` whenever the wording
  > changes. Keep this module and the kiosk's `lib/waiver.ts` in sync, or point
  > the kiosk at `GET /api/v1/mobile/properties/:property/waiver`, which serves
  > this module's output.
  """

  alias Ysc.Bookings.{PropertyInfo, WaiverVersion}

  @version "2026-12-03.2"
  @host_agreement_version "2026-12-03.1"
  @validity_months 12
  @club_name "Young Scandinavians Club (YSC)"

  @type section :: %{
          id: String.t(),
          kind: String.t(),
          title: String.t(),
          body: String.t()
        }

  @type t :: %{
          version: String.t(),
          sections: [section()],
          text: String.t(),
          sha256: String.t()
        }

  def version, do: @version
  def club_name, do: @club_name
  def validity_months, do: @validity_months

  @doc "Builds the waiver document for a property (`:tahoe` or `:clear_lake`)."
  @spec build(atom()) :: t()
  def build(property) when property in [:tahoe, :clear_lake] do
    property |> PropertyInfo.load() |> build_from_info()
  end

  @doc """
  Builds the document from kiosk-style property info: a map with string keys
  `"name"`, `"tabs"` (`[%{"title", "sections" => [%{"title", "content"}]}]`) and
  the legacy `"check_in_instructions"`, `"check_out_instructions"`,
  `"notices"`. Atom keys are accepted too.
  """
  @spec build_from_info(map() | nil) :: t()
  def build_from_info(info) do
    info = stringify(info)
    property_name = info["name"] || @club_name

    sections =
      [electronic_consent_section()] ++
        rules_sections(info) ++
        [release_section(property_name), guardian_section()]

    text =
      Enum.join(
        [
          "#{@club_name} — #{property_name} — Property Rules and Liability Release (version #{@version})"
          | Enum.map(sections, &"## #{&1.title}\n\n#{&1.body}")
        ],
        "\n\n"
      )

    %{
      version: @version,
      sections: sections,
      text: text,
      sha256: WaiverVersion.hash(text)
    }
  end

  @doc "True when the document includes club rules (not just the release)."
  def has_rules?(%{sections: sections}),
    do: Enum.any?(sections, &(&1.kind == "rules"))

  @doc "The member's per-stay host responsibility agreement for a property."
  @spec host_agreement(atom() | String.t() | nil) :: map()
  def host_agreement(property) when property in [:tahoe, :clear_lake] do
    property |> PropertyInfo.load() |> Map.get("name") |> host_agreement()
  end

  def host_agreement(property_name) do
    place = property_name || "the property"
    title = "Host responsibility for this reservation"

    body =
      Enum.join(
        [
          "As the member who reserved #{place}, I agree that for this stay:",
          "",
          "- I am responsible for **damage to the property** and for **extra cleaning** caused by me or anyone in my party, and I will pay the Club’s reasonable costs.",
          "- I am responsible for making sure everyone in my party **follows the property rules**, and I understand the Club may charge for or act on violations.",
          "- I will make sure **every adult in my party signs for themselves**, and that a parent or legal guardian signs for each child. I understand that I cannot sign the liability release for another adult or for someone else’s child.",
          "- To the extent California law allows, if a person in my party who has not signed the liability release brings a claim against the Club, I will indemnify the Club for that claim. I understand this does not replace each adult’s own signature.",
          "",
          "This host agreement applies to this reservation only."
        ],
        "\n"
      )

    text =
      "#{@club_name} — Host Responsibility Agreement (version #{@host_agreement_version})\n\n## #{title}\n\n#{body}"

    %{
      version: @host_agreement_version,
      title: title,
      body: body,
      text: text,
      sha256: WaiverVersion.hash(text)
    }
  end

  # ── Sections ────────────────────────────────────────────────────────────────

  defp electronic_consent_section do
    %{
      id: "electronic-consent",
      kind: "electronic",
      title: "Signing electronically",
      body:
        Enum.join(
          [
            "By using this kiosk you agree to read and sign the property rules and the liability release below **electronically**. Your typed name and the signature you draw on this screen have the same legal effect as a handwritten signature on paper.",
            "",
            "You do **not** have to sign electronically. If you prefer, choose **Use the paper sign-in book** and sign the paper book kept at the cabin instead. You can also choose this before you sign.",
            "",
            "You can get a copy of what you signed: enter your email on the signing screen and we will email it to you. A copy of the rules is also posted next to the kiosk."
          ],
          "\n"
        )
    }
  end

  defp release_section(property_name) do
    %{
      id: "release",
      kind: "release",
      title:
        "RELEASE OF LIABILITY AND ASSUMPTION OF RISK — PLEASE READ CAREFULLY",
      body:
        Enum.join(
          [
            "**By signing, you give up legal rights.**",
            "",
            "I understand that staying at and using #{property_name}, including its buildings, grounds, parking, roads, stairs, decks, heating and fireplaces, kitchen and water systems, and surrounding outdoor areas, involves risks of injury, illness, death and property damage. These include risks from weather, snow and ice, falling trees and branches, wildlife, fire, and the condition of the property. I voluntarily accept these risks.",
            "",
            "**I RELEASE AND AGREE NOT TO SUE #{String.upcase(@club_name)}, ITS DIRECTORS, OFFICERS, VOLUNTEERS, EMPLOYEES, MEMBERS AND AGENTS (THE \"CLUB\") FROM ANY CLAIM FOR INJURY, ILLNESS, DEATH OR LOSS OF PROPERTY ARISING FROM MY STAY OR MY USE OF THE PROPERTY, INCLUDING CLAIMS ARISING FROM THE CLUB'S ORDINARY NEGLIGENCE.**",
            "",
            "This release does not apply to the Club's gross negligence, willful misconduct, or violations of law, or to anything California law does not allow to be released.",
            "",
            "I am responsible for my own conduct and for the conduct of any minors I am responsible for. I have read the property rules above and agree to follow them.",
            "",
            "**This release covers this visit and my later visits to the property for #{@validity_months} months from the date I sign,** unless the Club changes the rules or this release, in which case I will be asked to sign the new version on my next visit.",
            "",
            "**I am signing for myself.** I understand that no one else, including the member who made the booking, can sign this release for me if I am an adult."
          ],
          "\n"
        )
    }
  end

  defp guardian_section do
    %{
      id: "guardian",
      kind: "guardian",
      title: "If you are signing for a child (under 18)",
      body:
        Enum.join(
          [
            "This applies only if you are signing as a **parent or legal guardian** of the minors you list.",
            "",
            "On behalf of each minor I list, I agree to the property rules and I give the release above, **including claims arising from the Club’s ordinary negligence**, for that minor’s claims.",
            "",
            "I confirm that I am the minor’s parent or legal guardian. I understand that an adult who is not a minor’s parent or legal guardian cannot sign for that minor.",
            "",
            "**This applies to this visit only.** A parent or legal guardian signs again for the minor on each visit."
          ],
          "\n"
        )
    }
  end

  # Every rules tab, falling back to the legacy free-text settings.
  defp rules_sections(info) do
    from_tabs =
      info["tabs"]
      |> List.wrap()
      |> Enum.flat_map(fn tab ->
        body =
          tab["sections"]
          |> List.wrap()
          |> Enum.map_join("\n\n", fn section ->
            if present?(section["title"]),
              do: "### #{section["title"]}\n\n#{section["content"]}",
              else: to_string(section["content"])
          end)
          |> String.trim()

        if body == "",
          do: [],
          else: [
            %{
              id: "rules-#{tab["id"]}",
              kind: "rules",
              title: tab["title"],
              body: body
            }
          ]
      end)

    if from_tabs == [] do
      legacy =
        [
          info["check_in_instructions"],
          info["check_out_instructions"],
          info["notices"]
        ]
        |> Enum.filter(&present?/1)

      if legacy == [],
        do: [],
        else: [
          %{
            id: "rules-info",
            kind: "rules",
            title: "Property rules",
            body: Enum.join(legacy, "\n\n")
          }
        ]
    else
      from_tabs
    end
  end

  defp present?(value) when is_binary(value), do: value != ""
  defp present?(_), do: false

  # Deep-stringify keys so callers can pass atom-keyed or JSON-decoded maps.
  defp stringify(nil), do: %{}

  defp stringify(info) when is_map(info), do: do_stringify(info)

  defp do_stringify(%{} = map) when not is_struct(map),
    do: Map.new(map, fn {k, v} -> {to_string(k), do_stringify(v)} end)

  defp do_stringify(list) when is_list(list),
    do: Enum.map(list, &do_stringify/1)

  defp do_stringify(other), do: other
end
