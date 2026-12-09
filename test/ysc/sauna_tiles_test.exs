defmodule Ysc.SaunaTilesTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures
  import Ysc.SaunaTilesFixtures

  alias Ysc.SaunaTiles
  alias Ysc.SaunaTiles.TileOrder

  defp usd(amount), do: Money.new(:USD, amount)

  describe "tile_tier_for_amount/1" do
    test "gives nothing below $200" do
      assert SaunaTiles.tile_tier_for_amount(usd("199.99")) == nil
      assert SaunaTiles.tile_tier_for_amount(usd(100)) == nil
      assert SaunaTiles.tile_tier_for_amount(usd(0)) == nil
    end

    test "gives a text-only tile from $200.00 up to $249.99" do
      assert SaunaTiles.tile_tier_for_amount(usd(200)) == :text_only
      assert SaunaTiles.tile_tier_for_amount(usd("249.99")) == :text_only
    end

    test "gives a clip art tile from $250.00" do
      assert SaunaTiles.tile_tier_for_amount(usd(250)) == :clip_art
      assert SaunaTiles.tile_tier_for_amount(usd(1_000)) == :clip_art
    end

    test "ignores amounts that are not US dollars" do
      assert SaunaTiles.tile_tier_for_amount(Money.new(:EUR, 500)) == nil
      assert SaunaTiles.tile_tier_for_amount(nil) == nil
    end
  end

  describe "ensure_order_for_donation/2" do
    test "creates no order below $200" do
      payment = tile_order_fixture().payment
      small = %{payment | amount: usd("199.99")}

      assert SaunaTiles.ensure_order_for_donation(small, %{}) == :none
    end

    test "creates one pending order per payment with a random token" do
      order = tile_order_fixture(amount: usd(200))

      assert order.tile_tier == :text_only
      assert order.status == :pending_design
      assert order.payment_id == order.payment.id
      assert String.length(order.token) >= 43

      assert {:ok, again} =
               SaunaTiles.ensure_order_for_donation(order.payment, %{
                 name: "Someone Else",
                 email: "else@example.com"
               })

      assert again.id == order.id
      assert again.token == order.token
      assert again.donor_email == "ada@example.com"
    end

    test "tokens differ between orders" do
      refute tile_order_fixture().token == tile_order_fixture().token
    end

    test "links the donating member" do
      user = user_fixture()
      order = tile_order_fixture(user: user)
      assert order.user_id == user.id
    end
  end

  describe "fund filter" do
    test "only Tahoe Kitchen Fund donations earn a tile" do
      other = donation_fixture(fund: "Sauna Roof Fund")

      assert SaunaTiles.ensure_order_for_donation(other, %{
               name: "A",
               email: "a@example.com"
             }) ==
               :none

      assert SaunaTiles.get_order_by_payment_id(other.id) == nil

      kitchen = donation_fixture()

      assert {:ok, %TileOrder{tile_tier: :clip_art}} =
               SaunaTiles.ensure_order_for_donation(kitchen, %{
                 name: "A",
                 email: "a@example.com"
               })
    end

    test "a donation with no fund recorded earns nothing" do
      payment = %{donation_fixture() | metadata: %{}}
      refute SaunaTiles.tile_fund?(payment)
      assert SaunaTiles.ensure_order_for_donation(payment, %{}) == :none
    end

    test "the fund name is matched ignoring case and spaces" do
      payment = %{
        donation_fixture()
        | metadata: %{"quickbooks_income_account" => "  tahoe KITCHEN fund "}
      }

      assert SaunaTiles.tile_fund?(payment)
    end
  end

  describe "lookup_donor/1" do
    test "finds a member's kitchen fund donations and totals them" do
      user = user_fixture()
      donation_fixture(user: user, amount: usd(100))
      donation_fixture(user: user, amount: usd("125.50"))
      donation_fixture(user: user, amount: usd(500), fund: "Sauna Roof Fund")

      lookup = SaunaTiles.lookup_donor(user.email)

      assert lookup.user.id == user.id
      assert length(lookup.donations) == 2
      assert Money.equal?(lookup.total, usd("225.50"))
    end

    test "finds a donor with no account by the email recorded at booking" do
      donation_fixture(email: "guest@example.com", amount: usd(100))
      donation_fixture(email: "guest@example.com", amount: usd(100))
      donation_fixture(email: "other@example.com", amount: usd(100))

      lookup = SaunaTiles.lookup_donor("  Guest@Example.com ")

      assert lookup.user == nil
      assert length(lookup.donations) == 2
      assert Money.equal?(lookup.total, usd(200))
    end

    test "matches the whole email, not part of a longer one" do
      donation_fixture(email: "xguest@example.com.au", amount: usd(100))
      assert SaunaTiles.lookup_donor("guest@example.com").donations == []
    end

    test "treats % and _ in the email literally" do
      donation_fixture(email: "a_b@example.com", amount: usd(100))
      assert SaunaTiles.lookup_donor("a%b@example.com").donations == []
      assert length(SaunaTiles.lookup_donor("a_b@example.com").donations) == 1
    end

    test "returns the donor's existing tile orders" do
      order = tile_order_fixture(email: "ada@example.com", name: "Ada")
      assert [found] = SaunaTiles.lookup_donor("ADA@example.com").orders
      assert found.id == order.id
    end

    test "is empty for a blank email" do
      lookup = SaunaTiles.lookup_donor("  ")
      assert lookup.donations == [] and lookup.orders == []
      assert Money.equal?(lookup.total, usd(0))
    end
  end

  describe "issue_manual_order/2" do
    setup do
      %{admin: user_fixture(%{role: :admin})}
    end

    test "creates a manual order with the admin and note, no single donation needed",
         %{
           admin: admin
         } do
      d1 = donation_fixture(email: "top@example.com", amount: usd(100))
      _d2 = donation_fixture(email: "top@example.com", amount: usd(125))

      assert {:ok, order} =
               SaunaTiles.issue_manual_order(admin, %{
                 "donor_name" => "Top Up",
                 "donor_email" => "top@example.com",
                 "tile_tier" => "text_only",
                 "admin_note" => "top-up, total $225 across 2 donations",
                 "payment_id" => d1.id
               })

      assert order.source == :admin
      assert order.issued_by_id == admin.id
      assert order.payment_id == d1.id
      assert order.tile_tier == :text_only
      assert order.admin_note == "top-up, total $225 across 2 donations"
      assert order.status == :pending_design
    end

    test "links the donor's account when there is one", %{admin: admin} do
      member = user_fixture()

      {:ok, order} =
        SaunaTiles.issue_manual_order(admin, %{
          "donor_name" => "Member",
          "donor_email" => member.email,
          "tile_tier" => "clip_art",
          "admin_note" => "two gifts"
        })

      assert order.user_id == member.id
      assert order.payment_id == nil
    end

    test "requires a note, a name and a valid type", %{admin: admin} do
      assert {:error, cs} =
               SaunaTiles.issue_manual_order(admin, %{
                 "donor_name" => "",
                 "tile_tier" => "gold",
                 "admin_note" => "  "
               })

      errors = errors_on(cs)
      assert errors[:admin_note]
      assert errors[:donor_name]
      assert errors[:tile_tier]
    end

    test "only a tile-fund donation can be linked, and only once", %{
      admin: admin
    } do
      other = donation_fixture(fund: "Sauna Roof Fund")

      attrs = %{
        "donor_name" => "A",
        "tile_tier" => "text_only",
        "admin_note" => "n"
      }

      assert {:error, cs} =
               SaunaTiles.issue_manual_order(
                 admin,
                 Map.put(attrs, "payment_id", other.id)
               )

      assert errors_on(cs)[:payment_id]

      kitchen = donation_fixture(amount: usd(100))

      assert {:ok, _} =
               SaunaTiles.issue_manual_order(
                 admin,
                 Map.put(attrs, "payment_id", kitchen.id)
               )

      assert {:error, cs} =
               SaunaTiles.issue_manual_order(
                 admin,
                 Map.put(attrs, "payment_id", kitchen.id)
               )

      assert hd(errors_on(cs)[:payment_id]) =~ "already has a tile order"
    end

    test "a bogus donation id is rejected", %{admin: admin} do
      assert {:error, cs} =
               SaunaTiles.issue_manual_order(admin, %{
                 "donor_name" => "A",
                 "tile_tier" => "text_only",
                 "admin_note" => "n",
                 "payment_id" => "not-an-id"
               })

      assert errors_on(cs)[:payment_id]
    end
  end

  describe "get_order_by_token/1" do
    test "finds only the order with that exact token" do
      one = tile_order_fixture()
      two = tile_order_fixture()

      assert SaunaTiles.get_order_by_token(one.token).id == one.id
      assert SaunaTiles.get_order_by_token(two.token).id == two.id
      assert SaunaTiles.get_order_by_token(one.token <> "x") == nil
      assert SaunaTiles.get_order_by_token("") == nil
      assert SaunaTiles.get_order_by_token(nil) == nil
    end

    test "an order id is not a token" do
      order = tile_order_fixture()
      assert SaunaTiles.get_order_by_token(order.id) == nil
    end
  end

  describe "design_changeset/2 limits" do
    setup do
      %{
        text_only: tile_order_fixture(amount: usd(200)),
        art: tile_order_fixture()
      }
    end

    test "text-only tiles take 23 characters per line", %{text_only: order} do
      line = String.duplicate("A", 23)

      assert %{valid?: true} =
               TileOrder.design_changeset(order, %{"line_1" => line})

      cs = TileOrder.design_changeset(order, %{"line_1" => line <> "A"})
      refute cs.valid?
      assert %{line_1: [msg]} = errors_on(cs)
      assert msg =~ "maximum is 23"
    end

    test "each of the three lines is checked", %{text_only: order} do
      long = String.duplicate("B", 24)

      cs =
        TileOrder.design_changeset(order, %{
          "line_1" => "ok",
          "line_2" => long,
          "line_3" => long
        })

      errors = errors_on(cs)
      refute Map.has_key?(errors, :line_1)
      assert Map.has_key?(errors, :line_2)
      assert Map.has_key?(errors, :line_3)
    end

    test "clip art leaves 19 characters per line", %{art: order} do
      line19 = String.duplicate("A", 19)

      assert %{valid?: true} =
               TileOrder.design_changeset(order, %{
                 "line_1" => line19,
                 "clip_art" => "sweden"
               })

      cs =
        TileOrder.design_changeset(order, %{
          "line_1" => line19 <> "A",
          "clip_art" => "sweden"
        })

      refute cs.valid?
      assert %{line_1: [msg]} = errors_on(cs)
      assert msg =~ "maximum is 19"
    end

    test "a $250 donor may skip the clip art and use all 23 characters", %{
      art: order
    } do
      assert %{valid?: true} =
               TileOrder.design_changeset(order, %{
                 "line_1" => String.duplicate("A", 23),
                 "clip_art" => ""
               })
    end

    test "spaces and punctuation count as characters", %{text_only: order} do
      assert %{valid?: true} =
               TileOrder.design_changeset(order, %{
                 "line_1" => "A. & B. LINDGREN-1  X"
               })

      # 22 + 1 trailing-visible punctuation = 24
      cs =
        TileOrder.design_changeset(order, %{
          "line_1" => String.duplicate(" ", 22) <> "A."
        })

      refute cs.valid?
    end

    test "trailing spaces are dropped, leading spaces kept", %{text_only: order} do
      cs = TileOrder.design_changeset(order, %{"line_1" => "  HEJ   "})
      assert Ecto.Changeset.get_field(cs, :line_1) == "  HEJ"
    end

    test "counts characters, not bytes", %{text_only: order} do
      assert %{valid?: true} =
               TileOrder.design_changeset(order, %{
                 "line_1" => String.duplicate("Å", 23)
               })
    end

    test "text-only donors cannot pick clip art", %{text_only: order} do
      cs =
        TileOrder.design_changeset(order, %{
          "line_1" => "HEJ",
          "clip_art" => "norway"
        })

      refute cs.valid?
      assert %{clip_art: [msg]} = errors_on(cs)
      assert msg =~ "$250"
    end

    test "only the known clip art is accepted", %{art: order} do
      cs =
        TileOrder.design_changeset(order, %{
          "line_1" => "HEJ",
          "clip_art" => "atlantis"
        })

      refute cs.valid?
      assert Map.has_key?(errors_on(cs), :clip_art)

      for art <- ~w(nordics denmark finland iceland norway sweden usa) do
        assert %{valid?: true} =
                 TileOrder.design_changeset(order, %{
                   "line_1" => "HEJ",
                   "clip_art" => art
                 })
      end
    end

    test "needs some text", %{text_only: order} do
      cs =
        TileOrder.design_changeset(order, %{"line_1" => "   ", "line_2" => ""})

      refute cs.valid?
      assert %{line_1: [_]} = errors_on(cs)
    end

    test "rejects line breaks and control characters", %{text_only: order} do
      cs = TileOrder.design_changeset(order, %{"line_1" => "HEJ\nDÅ"})
      refute cs.valid?
      assert %{line_1: [msg]} = errors_on(cs)
      assert msg =~ "line breaks"
    end

    test "a clip art tile may not exceed the narrower width even with art added later",
         %{art: order} do
      cs =
        TileOrder.design_changeset(order, %{
          "line_1" => String.duplicate("A", 20),
          "clip_art" => "usa"
        })

      refute cs.valid?
    end
  end

  describe "submit_design/2" do
    test "stores the design and marks the order submitted" do
      order = tile_order_fixture()

      assert {:ok, saved} =
               SaunaTiles.submit_design(order, %{
                 "line_1" => "PETER, NATALIA,",
                 "line_2" => "JOHANNA & ALEX",
                 "line_3" => "NORDSTRÖM",
                 "clip_art" => "sweden"
               })

      assert saved.status == :submitted
      assert saved.clip_art == :sweden
      assert saved.line_2 == "JOHANNA & ALEX"
      assert %DateTime{} = saved.submitted_at
    end

    test "can be edited again until finalized" do
      order = tile_order_fixture()
      {:ok, first} = SaunaTiles.submit_design(order, %{"line_1" => "FIRST"})

      assert {:ok, second} =
               SaunaTiles.submit_design(first, %{"line_1" => "SECOND"})

      assert second.line_1 == "SECOND"
      assert second.status == :submitted
    end

    test "returns the changeset when invalid and keeps the old design" do
      order = tile_order_fixture(amount: usd(200))
      {:ok, saved} = SaunaTiles.submit_design(order, %{"line_1" => "KEEP"})

      assert {:error, %Ecto.Changeset{}} =
               SaunaTiles.submit_design(saved, %{
                 "line_1" => String.duplicate("X", 24)
               })

      assert SaunaTiles.get_order_by_token(order.token).line_1 == "KEEP"
    end

    test "is refused once an admin has finalized the order" do
      order = tile_order_fixture()
      {:ok, saved} = SaunaTiles.submit_design(order, %{"line_1" => "FINAL"})
      assert SaunaTiles.finalize_submitted_orders() == 1

      # Even a stale struct from before the finalize is refused.
      assert {:error, :finalized} =
               SaunaTiles.submit_design(saved, %{"line_1" => "LATE"})

      reloaded = SaunaTiles.get_order_by_token(order.token)
      assert reloaded.status == :finalized
      assert reloaded.line_1 == "FINAL"
      refute SaunaTiles.editable?(reloaded)
    end
  end

  describe "finalize_submitted_orders/0 and counts_by_status/0" do
    test "finalizes only submitted orders" do
      pending = tile_order_fixture()
      submitted = tile_order_fixture()
      {:ok, _} = SaunaTiles.submit_design(submitted, %{"line_1" => "HEJ"})

      assert SaunaTiles.counts_by_status() ==
               %{pending_design: 1, submitted: 1, finalized: 0}

      assert SaunaTiles.finalize_submitted_orders() == 1

      assert SaunaTiles.counts_by_status() ==
               %{pending_design: 1, submitted: 0, finalized: 1}

      assert SaunaTiles.get_order_by_token(pending.token).status ==
               :pending_design
    end
  end
end
