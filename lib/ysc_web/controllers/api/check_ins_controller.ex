defmodule YscWeb.Api.CheckInsController do
  @moduledoc """
  REST API controller for performing property check-in from the kiosk.

  The kiosk replaces the paper sign-in book. Besides the booking(s) and
  vehicles, every check-in carries the electronic signatures of the people
  arriving and the exact waiver text they were shown (with its SHA-256), so the
  club can later prove who signed what and when.
  """
  use YscWeb, :controller

  alias Ysc.Bookings
  alias YscWeb.Workers.CheckInReceiptWorker

  action_fallback YscWeb.Api.FallbackController

  @max_signatures 50
  @max_waiver_bytes 200_000

  @signature_keys ~w(
    client_signature_id role full_name email phone receipt_email
    signature_strokes signature_width signature_height minors
    consent_electronic liability_release_acknowledged signed_at kiosk_device_id
    host_agreement_acknowledged
  )

  @returning_keys ~w(
    client_arrival_id role full_name email phone arrived_at kiosk_device_id
    host_agreement_acknowledged
  )

  @doc """
  Perform check-in for one or more bookings.

  Request body (JSON):
    - property: "tahoe" or "clear_lake" (required)
    - booking_ids: list of booking IDs or reference IDs (required)
    - rules_agreed: boolean (required, must be true)
    - client_check_in_id: string 8-64 chars (required). Idempotency key: a
      replay returns the original check-in.
    - kiosk_device_id: string (optional)
    - waiver: { "version": "...", "sha256": "<hex>", "text": "<exact text shown>" } (required)
    - host_agreement: { "version", "sha256", "text" } (required): the member's
      per-visit host responsibility agreement. The member's own signature or
      returning entry must carry `"host_agreement_acknowledged": true`.
    - returning: list (optional) of adults whose earlier signature is still valid
      (current waiver version, within 12 months). Each:
        { "client_arrival_id", "role": "member"|"adult_guest", "full_name",
          "email"?, "phone"?, "arrived_at": ISO 8601 UTC,
          "host_agreement_acknowledged"? }
      The server re-verifies coverage; children are never "returning".
    - signatures: list (required unless everyone is returning), each:
        { "client_signature_id", "role": "member"|"adult_guest"|"parent_guardian",
          "full_name", "email"?, "phone"?, "receipt_email"?,
          "signature_strokes": ["M0 0 L..."], "signature_width", "signature_height",
          "minors": [{"first_name","last_name"}] (parent_guardian only),
          "consent_electronic": true, "liability_release_acknowledged": true,
          "signed_at": ISO 8601 UTC (device clock), "kiosk_device_id"? }
      The booking `member` must appear in `signatures` or `returning`.
    - vehicles: list of vehicle objects (optional)
  """
  def create(conn, params) do
    case Bookings.get_check_in_by_client_id(params["client_check_in_id"]) do
      %Ysc.Bookings.CheckIn{} = existing ->
        conn |> put_status(:ok) |> render(:show, check_in: existing)

      nil ->
        do_create(conn, params)
    end
  end

  defp do_create(conn, params) do
    with {:ok, property} <- extract_property(params),
         {:ok, booking_ids} <- extract_booking_ids(params),
         {:ok, rules_agreed} <- extract_rules_agreed(params),
         {:ok, client_check_in_id} <- extract_client_check_in_id(params),
         {:ok, waiver} <- extract_waiver(params),
         {:ok, host_agreement} <- extract_host_agreement(params),
         {:ok, signatures} <- extract_signatures(params, allow_empty: true),
         {:ok, returning} <- extract_returning(params),
         :ok <- require_member_covered(signatures, returning),
         :ok <- require_host_acknowledged(signatures, returning),
         :ok <- require_unique_arrival_ids(returning),
         {:ok, bookings} <- resolve_bookings(booking_ids, property),
         :ok <- require_single_owner(bookings),
         :ok <- Bookings.validate_bookings_for_check_in(bookings),
         vehicles = extract_vehicles(params),
         attrs = %{
           rules_agreed: rules_agreed,
           bookings: bookings,
           vehicles: vehicles,
           signatures: signatures,
           returning: returning,
           waiver: waiver,
           host_agreement: host_agreement,
           client_check_in_id: client_check_in_id,
           kiosk_device_id: params["kiosk_device_id"]
         },
         {:ok, check_in} <- Bookings.create_check_in(attrs) do
      CheckInReceiptWorker.enqueue_for(check_in.signatures)

      conn
      |> put_status(:created)
      |> render(:show, check_in: check_in)
    end
  end

  @doc """
  Add signatures for people who arrive after the booking was checked in.

  Request body (JSON): `property`, `booking_id` (id or reference id), `waiver`,
  `signatures` and/or `returning` (same shapes as `create`; each person signs
  for themselves, or is confirmed against a still-valid earlier signature).
  """
  def add_signatures(conn, params) do
    with {:ok, property} <- extract_property(params),
         {:ok, booking_ids} <-
           extract_booking_ids(%{"booking_ids" => [params["booking_id"]]}),
         {:ok, waiver} <- extract_waiver(params),
         {:ok, signatures} <- extract_signatures(params, allow_empty: true),
         {:ok, returning} <- extract_returning(params),
         :ok <- require_anyone(signatures, returning),
         :ok <- require_unique_arrival_ids(returning),
         :ok <- reject_host_acknowledgment(signatures, returning),
         {:ok, [booking]} <- resolve_bookings(booking_ids, property),
         {:ok, check_in, inserted_ids} <-
           Bookings.add_late_signatures(booking, signatures, returning, waiver) do
      # Only signatures this request inserted: a replay must not email again.
      check_in.signatures
      |> Enum.filter(&(&1.client_signature_id in inserted_ids))
      |> CheckInReceiptWorker.enqueue_for()

      conn
      |> put_status(:created)
      |> render(:show, check_in: check_in)
    end
  end

  @doc """
  Does this person already have a waiver that is still valid?

  Request body (JSON): `property`, `waiver_sha256` (the version the kiosk is
  about to show), `role` (`"member"` or `"adult_guest"`), and either
  `booking_id` (member) or `full_name` + (`email` or `phone`) (guests).

  Response: `{ "data": { "valid": true, "signed_at", "waiver_version",
  "expires_at" } }` or `{ "data": { "valid": false, "reason":
  "none" | "outdated" | "expired" } }`. Fall back to a full signature whenever
  `valid` is false.
  """
  def waiver_lookup(conn, params) do
    with {:ok, property} <- extract_property(params),
         {:ok, sha} <- extract_sha(params),
         {:ok, identity, bookings} <- extract_identity(params, property) do
      user_ids = bookings |> Enum.map(& &1.user_id) |> Enum.reject(&is_nil/1)

      data =
        case Bookings.find_waiver_coverage(identity, sha, user_ids) do
          {:ok, signature} ->
            %{
              valid: true,
              signed_at: DateTime.to_iso8601(signature.inserted_at),
              waiver_version: signature.waiver_version.version,
              expires_at:
                signature.inserted_at
                |> DateTime.add(
                  Bookings.waiver_validity_days() * 86_400,
                  :second
                )
                |> DateTime.to_iso8601()
            }

          {:error, reason} ->
            %{valid: false, reason: Atom.to_string(reason)}
        end

      json(conn, %{data: data})
    end
  end

  defp extract_sha(%{"waiver_sha256" => sha}) when is_binary(sha),
    do: {:ok, String.downcase(sha)}

  defp extract_sha(_), do: {:error, "waiver_sha256 is required"}

  defp extract_identity(%{"role" => "member", "booking_id" => id}, property)
       when is_binary(id) do
    with {:ok, bookings} <- resolve_bookings([id], property) do
      {:ok, %{role: "member"}, bookings}
    end
  end

  defp extract_identity(%{"role" => "adult_guest"} = params, _property) do
    if valid_identity_fields?(%{
         "role" => "adult_guest",
         "full_name" => params["full_name"],
         "email" => params["email"],
         "phone" => params["phone"]
       }) do
      {:ok,
       %{
         role: "adult_guest",
         full_name: params["full_name"],
         email: params["email"],
         phone: params["phone"]
       }, []}
    else
      {:error,
       "full_name must be a string and email/phone must be strings or null"}
    end
  end

  defp extract_identity(_params, _property) do
    {:error,
     "role must be 'member' (with booking_id) or 'adult_guest' (with full_name and email or phone)"}
  end

  defp extract_host_agreement(%{
         "host_agreement" => %{
           "text" => text,
           "sha256" => sha,
           "version" => version
         }
       })
       when is_binary(text) and text != "" and
              byte_size(text) <= @max_waiver_bytes and is_binary(sha) and
              is_binary(version) do
    {:ok,
     %{"body" => text, "sha256" => String.downcase(sha), "version" => version}}
  end

  defp extract_host_agreement(_params) do
    {:error,
     "host_agreement is required: { version, sha256, text } with the exact text shown"}
  end

  defp extract_returning(%{"returning" => returning})
       when is_list(returning) and length(returning) <= @max_signatures do
    if Enum.all?(returning, &is_map/1) do
      entries = Enum.map(returning, &Map.take(&1, @returning_keys))

      if Enum.all?(entries, &valid_identity_fields?/1) do
        {:ok, entries}
      else
        {:error,
         "returning entries need string role/full_name and string-or-null email/phone"}
      end
    else
      {:error, "each returning entry must be an object"}
    end
  end

  defp extract_returning(%{"returning" => _}),
    do: {:error, "returning must be a list"}

  defp extract_returning(_params), do: {:ok, []}

  defp require_unique_arrival_ids(returning) do
    ids = Enum.map(returning, & &1["client_arrival_id"])

    if Enum.all?(ids, &(is_binary(&1) and byte_size(&1) in 3..80)) and
         length(Enum.uniq(ids)) == length(ids) do
      :ok
    else
      {:error,
       "each returning entry needs a unique client_arrival_id (3-80 characters)"}
    end
  end

  # Free-text identity fields must be strings (or absent) before we normalize them.
  defp valid_identity_fields?(entry) do
    is_binary(entry["full_name"]) and is_binary(entry["role"]) and
      (is_nil(entry["email"]) or is_binary(entry["email"])) and
      (is_nil(entry["phone"]) or is_binary(entry["phone"]))
  end

  # Coverage for a returning member is bound to the booking owner, so one
  # check-in must not mix bookings of different owners.
  defp require_single_owner(bookings) do
    if bookings |> Enum.map(& &1.user_id) |> Enum.uniq() |> length() <= 1 do
      :ok
    else
      {:error, "all bookings in one check-in must belong to the same member"}
    end
  end

  # The host agreement is a per-reservation acknowledgment recorded only at
  # check-in, together with the agreement text it refers to.
  defp reject_host_acknowledgment(signatures, returning) do
    if Enum.any?(
         signatures ++ returning,
         &(&1["role"] == "member" and &1["host_agreement_acknowledged"] == true)
       ) do
      {:error,
       "host_agreement_acknowledged is only accepted when checking in (with host_agreement)"}
    else
      :ok
    end
  end

  defp require_anyone([], []),
    do: {:error, "signatures or returning is required: someone must be listed"}

  defp require_anyone(_, _), do: :ok

  defp require_member_covered(signatures, returning) do
    if Enum.any?(signatures, &(&1["role"] == "member")) or
         Enum.any?(returning, &(&1["role"] == "member")) do
      :ok
    else
      {:error,
       "the member's own signature (or valid waiver on file) is required to check in"}
    end
  end

  defp require_host_acknowledged(signatures, returning) do
    acked? =
      (signatures ++ returning)
      |> Enum.any?(
        &(&1["role"] == "member" and &1["host_agreement_acknowledged"] == true)
      )

    if acked? do
      :ok
    else
      {:error, "the member must acknowledge the host responsibility agreement"}
    end
  end

  defp extract_property(%{"property" => "tahoe"}), do: {:ok, :tahoe}
  defp extract_property(%{"property" => "clear_lake"}), do: {:ok, :clear_lake}

  defp extract_property(%{"property" => _}) do
    {:error, "invalid property. Use 'tahoe' or 'clear_lake'"}
  end

  defp extract_property(_params) do
    {:error, "property is required. Use 'tahoe' or 'clear_lake'"}
  end

  defp extract_booking_ids(%{"booking_ids" => ids})
       when is_list(ids) and ids != [] do
    if Enum.all?(ids, &(is_binary(&1) or is_integer(&1))) do
      {:ok, ids}
    else
      {:error, "each booking_id must be a string or integer"}
    end
  end

  defp extract_booking_ids(%{"booking_ids" => _}) do
    {:error, "booking_ids must be a non-empty list"}
  end

  defp extract_booking_ids(_params) do
    {:error, "booking_ids is required"}
  end

  defp extract_rules_agreed(%{"rules_agreed" => true}), do: {:ok, true}

  defp extract_rules_agreed(%{"rules_agreed" => _}) do
    {:error, "rules_agreed must be true to complete check-in"}
  end

  defp extract_rules_agreed(_params) do
    {:error, "rules_agreed is required and must be true"}
  end

  defp extract_client_check_in_id(%{"client_check_in_id" => id})
       when is_binary(id) and byte_size(id) >= 8 and byte_size(id) <= 64,
       do: {:ok, id}

  defp extract_client_check_in_id(_params) do
    {:error, "client_check_in_id is required (8-64 characters)"}
  end

  defp extract_waiver(%{
         "waiver" => %{"text" => text, "sha256" => sha, "version" => version}
       })
       when is_binary(text) and text != "" and
              byte_size(text) <= @max_waiver_bytes and
              is_binary(sha) and is_binary(version) do
    sha = String.downcase(sha)

    if Ysc.Bookings.WaiverVersion.hash(text) == sha do
      {:ok, %{"body" => text, "sha256" => sha, "version" => version}}
    else
      {:error, "waiver sha256 does not match the SHA-256 of the waiver text"}
    end
  end

  defp extract_waiver(_params) do
    {:error,
     "waiver is required: { version, sha256, text } with the exact text shown"}
  end

  defp extract_signatures(params, opts) do
    allow_empty? = Keyword.get(opts, :allow_empty, false)

    case Map.fetch(params, "signatures") do
      # Absent is fine only when everyone is returning.
      :error when allow_empty? ->
        {:ok, []}

      {:ok, signatures}
      when is_list(signatures) and length(signatures) <= @max_signatures ->
        cond do
          not Enum.all?(signatures, &is_map/1) ->
            {:error, "each signature must be an object"}

          signatures == [] and not allow_empty? ->
            {:error,
             "signatures is required: a non-empty list (max #{@max_signatures})"}

          true ->
            {:ok, Enum.map(signatures, &Map.take(&1, @signature_keys))}
        end

      # Present but unusable (not a list, or too many): never silently dropped.
      _ ->
        {:error,
         "signatures must be a list of at most #{@max_signatures} signature objects"}
    end
  end

  defp resolve_bookings(ids, property) do
    bookings =
      Enum.reduce_while(ids, [], fn id, acc ->
        id_str = to_string(id)

        booking =
          case Bookings.get_booking_by_reference_id(id_str) do
            nil ->
              try do
                Bookings.get_booking!(id_str)
              rescue
                Ecto.NoResultsError -> nil
              end

            b ->
              b
          end

        cond do
          is_nil(booking) ->
            {:halt, {:error, "booking not found: #{id_str}"}}

          booking.property != property ->
            {:halt,
             {:error,
              "booking #{id_str} belongs to property '#{booking.property}', not '#{property}'"}}

          true ->
            {:cont, [booking | acc]}
        end
      end)

    case bookings do
      {:error, reason} -> {:error, reason}
      list -> {:ok, Enum.reverse(list)}
    end
  end

  defp extract_vehicles(%{"vehicles" => vehicles}) when is_list(vehicles) do
    if Enum.all?(vehicles, &is_map/1) do
      Enum.map(vehicles, fn v ->
        %{
          "type" => Map.get(v, "type", ""),
          "color" => Map.get(v, "color", ""),
          "make" => Map.get(v, "make", "")
        }
      end)
    else
      []
    end
  end

  defp extract_vehicles(_params), do: []
end
