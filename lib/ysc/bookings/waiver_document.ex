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

  @version "2026-12-03.3"
  @host_agreement_version "2026-12-03.2"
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
  `"notices"`, and `"property"` (`"tahoe"` | `"clear_lake"`, selects the hazard
  list; defaults to tahoe like the kiosk). Atom keys are accepted too.
  """
  @spec build_from_info(map() | nil) :: t()
  def build_from_info(info) do
    info = stringify(info)
    property_name = info["name"] || @club_name

    sections =
      [electronic_consent_section()] ++
        rules_sections(info) ++
        [
          assumption_section(property_name, profile_for(info)),
          release_section(property_name),
          medical_section(),
          guardian_section(),
          general_section()
        ]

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
          "- **Financial responsibility.** I am responsible for all registered and unregistered guests in my party. I will reimburse YSC for property damage, excessive cleaning, towing or municipal fines, bear-trash or bear-wire violations, and unpaid or unauthorized guests caused by me or my guests, and I authorize YSC to charge my payment method on file or assess member penalties under club policy.",
          "- **Rules.** I will make sure everyone in my party follows the property rules.",
          "- **Everyone signs for themselves.** Before they use the cabin, I will make sure **every adult guest (18+) completes their own liability waiver**, and that a **parent or legal guardian signs for each minor**. I understand I cannot sign the liability release for another adult or for someone else’s child.",
          "- **Indemnity.** To the extent California law allows, I will indemnify, defend, and hold harmless the Released Parties from claims, losses, and expenses (including reasonable attorneys’ fees) brought by third parties, including unregistered or unsigned guests I permit on the property, arising from my breach of this agreement or the negligent or willful acts of me or my guests. This does not replace each adult’s own signature.",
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
            "By using this kiosk you consent to read and sign this agreement **electronically** (California Uniform Electronic Transactions Act, Civ. Code § 1633.1 et seq.). Your typed name and the signature you draw on this screen have the same legal effect as a handwritten signature on paper.",
            "",
            "This agreement covers your current stay **and your later visits for #{@validity_months} months from the date you sign**, or until YSC issues an updated version that requires a new signature, whichever comes first.",
            "",
            "You do **not** have to sign electronically. If you prefer, choose **Use the paper sign-in book** and sign the paper book kept at the cabin instead. You can also choose this before you sign.",
            "",
            "You can get a copy of what you signed: enter your email on the signing screen and we will email it to you. A copy of the rules is also posted next to the kiosk."
          ],
          "\n"
        )
    }
  end

  # Courts enforce an express assumption of risk more reliably when the
  # foreseeable hazards are named, so the hazards are per property.
  # Clear Lake's list is a generic placeholder until the club supplies the real one.
  @profiles %{
    "tahoe" => %{
      address: "2685 Cedar Lane, Homewood, CA 96141",
      hazards: [
        "snow, ice, freezing temperatures, and slippery driveways, decks, walkways, and stairs",
        "steep interior stairs",
        "operation of a wood-burning stove and heating equipment",
        "contact with the cabin’s electric bear-deterrent wire system",
        "encounters with bears and other wildlife",
        "mountain and winter driving hazards",
        "limited or delayed access to emergency medical services, and no staff on site"
      ]
    },
    "clear_lake" => %{
      address: nil,
      hazards: [
        "stairs, decks, docks, and uneven ground",
        "water and lake activities",
        "operation of fireplaces, stoves, and heating equipment",
        "fire and wildfire smoke",
        "encounters with wildlife",
        "rural road and driving hazards",
        "limited or delayed access to emergency medical services, and no staff on site"
      ]
    }
  }

  defp profile_for(info),
    do: Map.get(@profiles, info["property"], @profiles["tahoe"])

  defp assumption_section(property_name, profile) do
    where =
      if profile.address,
        do: "#{property_name} (#{profile.address})",
        else: property_name

    %{
      id: "assumption-of-risk",
      kind: "assumption",
      title: "Express assumption of risk",
      body:
        Enum.join(
          [
            "I understand that staying at #{where}, an unstaffed property, involves inherent and substantial risks of personal injury, illness, death, and property damage. These risks include, without limitation:",
            ""
          ] ++
            Enum.map(profile.hazards, &"- #{&1}") ++
            [
              "",
              "I knowingly and voluntarily assume all such risks, both known and unknown, from my presence at and use of the property and its grounds."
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
        "RELEASE OF LIABILITY AND WAIVER OF ORDINARY NEGLIGENCE — PLEASE READ CAREFULLY",
      body:
        Enum.join(
          [
            "**By signing, you give up legal rights.**",
            "",
            "**TO THE FULLEST EXTENT PERMITTED BY CALIFORNIA LAW, I, ON BEHALF OF MYSELF, MY HEIRS, EXECUTORS, ADMINISTRATORS, AND ASSIGNS, RELEASE, WAIVE, AND AGREE NOT TO SUE #{String.upcase(@club_name)}, ITS BOARD OF DIRECTORS, OFFICERS, CABIN MASTERS, VOLUNTEERS, EMPLOYEES, AND AGENTS (THE \"RELEASED PARTIES\") FROM ANY CLAIM, DEMAND, OR LIABILITY FOR PERSONAL INJURY, ILLNESS, DEATH, OR LOSS OF PROPERTY ARISING OUT OF MY STAY AT OR USE OF #{String.upcase(property_name)}, WHETHER CAUSED BY THE ORDINARY NEGLIGENCE OF THE RELEASED PARTIES OR OTHERWISE.**",
            "",
            "This release does not apply to gross negligence, willful misconduct, or liability that cannot be waived under California Civil Code § 1668.",
            "",
            "I am responsible for my own conduct and for the conduct of any minors I am responsible for. I have read the property rules above and agree to follow them.",
            "",
            "**I am signing for myself.** I understand that no one else, including the member who made the booking, can sign this release for me if I am an adult."
          ],
          "\n"
        )
    }
  end

  defp medical_section do
    %{
      id: "emergency-medical",
      kind: "medical",
      title: "Emergency medical authorization",
      body:
        "If I am injured or ill and cannot communicate my consent, I authorize YSC representatives or emergency personnel to arrange emergency medical care and transportation for me, **at my own expense**."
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
            "On behalf of each minor I list, I consent to the minor staying at the property, and I agree to the property rules, the assumption of risk, the emergency medical authorization, and the release above, **including claims arising from the Released Parties’ ordinary negligence**, for that minor’s claims.",
            "",
            "I confirm that I am the minor’s parent or legal guardian. I understand that an adult who is not a minor’s parent or legal guardian cannot sign for that minor, including another family’s children.",
            "",
            "**This applies to this visit only.** A parent or legal guardian signs again for the minor on each visit."
          ],
          "\n"
        )
    }
  end

  defp general_section do
    %{
      id: "general",
      kind: "general",
      title: "Severability and governing law",
      body:
        "This agreement is governed by the laws of the State of California. If any provision is held invalid or unenforceable, the remaining provisions stay in full force and effect."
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
