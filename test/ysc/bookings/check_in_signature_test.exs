defmodule Ysc.Bookings.CheckInSignatureTest do
  @moduledoc """
  Pure changeset tests (no database) for the kiosk's electronic signatures and
  the waiver versions they reference.
  """
  use ExUnit.Case, async: true

  alias Ysc.Bookings.{CheckInSignature, WaiverVersion}

  @text "Rules.\n\nI release the club from ordinary negligence — “really”. 😀"

  defp waiver do
    %WaiverVersion{
      id: "01ARZ3NDEKTSV4RRFFQ69G5FAV",
      sha256: WaiverVersion.hash(@text),
      version: "v1",
      body: @text
    }
  end

  defp attrs(overrides) do
    Map.merge(
      %{
        "client_signature_id" => "sig-12345678",
        "role" => "member",
        "full_name" => "  Jane Member ",
        "signature_strokes" => ["M0 0 L1 1"],
        "signature_width" => 400,
        "signature_height" => 160,
        "minors" => [],
        "consent_electronic" => true,
        "liability_release_acknowledged" => true,
        "signed_at" => "2026-12-03T20:15:30.123456Z"
      },
      overrides
    )
  end

  defp changeset(overrides \\ %{}) do
    CheckInSignature.changeset(
      %CheckInSignature{},
      attrs(overrides),
      "01ARZ3NDEKTSV4RRFFQ69G5FAW",
      waiver()
    )
  end

  describe "WaiverVersion" do
    test "hash/1 is the lowercase hex SHA-256 of the UTF-8 text" do
      assert WaiverVersion.hash("abc") ==
               "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

      assert WaiverVersion.hash("") ==
               "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    end

    test "accepts a body whose hash matches" do
      cs =
        WaiverVersion.changeset(%WaiverVersion{}, %{
          "sha256" => WaiverVersion.hash(@text),
          "version" => "v1",
          "body" => @text
        })

      assert cs.valid?
    end

    test "rejects a body that does not match the claimed hash" do
      cs =
        WaiverVersion.changeset(%WaiverVersion{}, %{
          "sha256" => String.duplicate("a", 64),
          "version" => "v1",
          "body" => @text
        })

      refute cs.valid?

      assert {"does not match the SHA-256 of the waiver text", _} =
               cs.errors[:sha256]
    end
  end

  describe "CheckInSignature.changeset/4" do
    test "valid member signature trims the name and records a tamper-evidence hash" do
      cs = changeset()
      assert cs.valid?
      assert Ecto.Changeset.get_field(cs, :full_name) == "Jane Member"
      assert Ecto.Changeset.get_field(cs, :waiver_version_id) == waiver().id
      assert Ecto.Changeset.get_field(cs, :record_hash) =~ ~r/\A[0-9a-f]{64}\z/
    end

    test "record hash changes when the signed content changes" do
      a = Ecto.Changeset.get_field(changeset(), :record_hash)

      b =
        Ecto.Changeset.get_field(
          changeset(%{"full_name" => "Jane Other"}),
          :record_hash
        )

      c =
        Ecto.Changeset.get_field(
          changeset(%{"signature_strokes" => ["M5 5 L6 6"]}),
          :record_hash
        )

      assert a != b
      assert a != c
      assert a == Ecto.Changeset.get_field(changeset(), :record_hash)
    end

    test "consent to electronic signing must be affirmative" do
      refute changeset(%{"consent_electronic" => false}).valid?
      refute changeset(%{"consent_electronic" => nil}).valid?
    end

    test "the liability release must be acknowledged" do
      refute changeset(%{"liability_release_acknowledged" => false}).valid?
    end

    test "a drawn signature is required" do
      refute changeset(%{"signature_strokes" => []}).valid?
      refute changeset(%{"signature_strokes" => [" "]}).valid?
    end

    test "name, role and signing time are required" do
      refute changeset(%{"full_name" => " "}).valid?
      refute changeset(%{"role" => "boss"}).valid?
      refute changeset(%{"signed_at" => nil}).valid?
    end

    test "a parent/guardian must list named minors; others must not" do
      minor = %{"first_name" => "Kid", "last_name" => "Parent"}

      refute changeset(%{"role" => "parent_guardian"}).valid?

      assert changeset(%{"role" => "parent_guardian", "minors" => [minor]}).valid?

      refute changeset(%{
               "role" => "parent_guardian",
               "minors" => [%{"first_name" => "Kid", "last_name" => " "}]
             }).valid?

      refute changeset(%{"role" => "adult_guest", "minors" => [minor]}).valid?
    end

    test "rejects malformed email addresses" do
      refute changeset(%{"email" => "nope"}).valid?
      refute changeset(%{"receipt_email" => "nope"}).valid?
      assert changeset(%{"receipt_email" => "jane@example.com"}).valid?
    end
  end
end
