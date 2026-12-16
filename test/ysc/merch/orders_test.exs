defmodule Ysc.Merch.OrdersTest do
  use Ysc.DataCase, async: true

  import Ysc.AccountsFixtures
  import Ysc.EventsFixtures
  import Ysc.MerchFixtures

  alias Ysc.Merch.{Order, Orders}

  setup do
    user = user_fixture()

    tee =
      variant_fixture(nil, %{
        retail_price: Money.new(:USD, "25"),
        name: "Tee / Black / M"
      })

    sticker = variant_fixture(nil, %{retail_price: Money.new(:USD, "3.50")})
    lines = cart_lines_fixture(user, [{tee, 2}, {sticker, 4}])
    %{user: user, tee: tee, sticker: sticker, lines: lines}
  end

  defp create(user, lines, opts \\ []) do
    Orders.create_pending_purchase(
      user,
      lines,
      Keyword.get(opts, :address, shipping_address_fixture()),
      Keyword.get(opts, :option, shipping_option_fixture())
    )
  end

  test "keeps the delivery estimate of the shipping option the member chose", %{
    user: user,
    lines: lines
  } do
    option =
      shipping_option_fixture(%{
        min_date: ~D[2026-10-26],
        max_date: ~D[2026-10-29]
      })

    assert {:ok, order} = create(user, lines, option: option)
    assert order.delivery_estimate_min == ~D[2026-10-26]
    assert order.delivery_estimate_max == ~D[2026-10-29]

    # An option without dates (an older quote) is fine too.
    assert {:ok, other} =
             create(
               user_fixture(),
               cart_lines_fixture(user_fixture(), [{variant_fixture(), 1}])
             )

    assert other.delivery_estimate_min == nil
  end

  test "snapshots items, prices, address and totals", %{
    user: user,
    lines: lines
  } do
    assert {:ok, %Order{} = order} = create(user, lines)

    assert order.kind == :purchase
    assert order.status == :pending
    assert order.user_id == user.id
    assert order.reference_id =~ ~r/^MRC-\d{6}-[A-Z0-9]{5}$/
    assert order.recipient_name == "Ada Lovelace"
    assert order.state_code == "CA"
    assert order.email == user.email
    assert order.shipping_method == "STANDARD"

    # 2 x 25 + 4 x 3.50 = 64.00, + 5.95 shipping
    assert Money.equal?(order.subtotal, Money.new(:USD, "64"))
    assert Money.equal?(order.shipping_amount, Money.new(:USD, "5.95"))
    assert Money.equal?(order.total_amount, Money.new(:USD, "69.95"))

    assert length(order.items) == 2
    tee_item = Enum.find(order.items, &(&1.quantity == 2))
    assert tee_item.name == "Tee / Black / M"
    assert Money.equal?(tee_item.unit_price, Money.new(:USD, "25"))
  end

  test "later price changes do not alter the order", %{
    user: user,
    lines: lines,
    tee: tee
  } do
    {:ok, order} = create(user, lines)

    tee
    |> Ecto.Changeset.change(retail_price: Money.new(:USD, "99"))
    |> Repo.update!()

    reloaded = Orders.get_order!(order.id)
    item = Enum.find(reloaded.items, &(&1.quantity == 2))
    assert Money.equal?(item.unit_price, Money.new(:USD, "25"))
    assert Money.equal?(reloaded.total_amount, Money.new(:USD, "69.95"))
  end

  test "an identical pending checkout is reused", %{user: user, lines: lines} do
    {:ok, first} = create(user, lines)
    {:ok, second} = create(user, lines)
    assert first.id == second.id
    assert Repo.aggregate(Order, :count) == 1
  end

  test "an identical pending checkout older than 24 hours is still reused", %{
    user: user,
    lines: lines
  } do
    {:ok, first} = create(user, lines)

    stale =
      DateTime.add(DateTime.utc_now(), -25, :hour) |> DateTime.truncate(:second)

    from(o in Order, where: o.id == ^first.id)
    |> Repo.update_all(set: [inserted_at: stale])

    {:ok, second} = create(user, lines)
    assert second.id == first.id
    assert Repo.aggregate(Order, :count) == 1
  end

  test "any change creates a new order", %{user: user, lines: lines, tee: tee} do
    {:ok, first} = create(user, lines)

    {:ok, other_address} =
      create(user, lines,
        address: shipping_address_fixture(%{"zip" => "94106"})
      )

    {:ok, other_shipping} =
      create(user, lines,
        option:
          shipping_option_fixture(%{id: "EXPRESS", rate: Money.new(:USD, "12")})
      )

    {:ok, _} = Ysc.Merch.Cart.set_quantity(user, tee.id, 3)
    {:ok, other_items} = create(user, Ysc.Merch.Cart.list(user))

    ids = Enum.map([first, other_address, other_shipping, other_items], & &1.id)
    assert length(Enum.uniq(ids)) == 4
  end

  test "other members' and settled orders are not reused", %{
    user: user,
    lines: lines
  } do
    {:ok, first} = create(user, lines)
    first |> Ecto.Changeset.change(status: :paid) |> Repo.update!()

    assert {:ok, second} = create(user, lines)
    refute second.id == first.id

    stranger = user_fixture()
    stranger_lines = cart_lines_fixture(stranger, [{variant_fixture(), 1}])
    assert {:ok, %Order{user_id: id}} = create(stranger, stranger_lines)
    assert id == stranger.id
  end

  test "rejects empty carts and unavailable lines", %{
    user: user,
    tee: tee
  } do
    assert {:error, :empty_cart} = create(user, [])

    tee |> Ecto.Changeset.change(available: false) |> Repo.update!()

    assert {:error, :unavailable_items} =
             create(user, Ysc.Merch.Cart.list(user))

    refute Enum.all?(Ysc.Merch.Cart.list(user), & &1.available?)
  end

  test "get_user_order only returns the member's own order", %{
    user: user,
    lines: lines
  } do
    {:ok, order} = create(user, lines)

    assert %Order{id: id} = Orders.get_user_order(user, order.id)
    assert id == order.id
    assert Orders.get_user_order(user_fixture(), order.id) == nil
    assert Orders.get_user_order(user, Ecto.ULID.generate()) == nil
    assert Orders.get_user_order(user, "garbage") == nil
  end

  test "get_user_order loads receipt fields and omits Printful ids and users.*",
       %{user: user, lines: lines, tee: tee} do
    image =
      image_fixture(%{
        upload_data: %{"original" => "fat-json"},
        content_hash: "abc123"
      })

    tee |> Ecto.Changeset.change(image_id: image.id) |> Repo.update!()

    {:ok, order} = create(user, lines)

    order
    |> Ecto.Changeset.change(%{
      status: :shipped,
      payment_intent_id: "pi_receipt",
      printful_order_id: 90_001
    })
    |> Repo.update!()

    shipment =
      %Ysc.Merch.Shipment{}
      |> Ysc.Merch.Shipment.changeset(%{
        order_id: order.id,
        printful_shipment_id: 91_001,
        carrier: "USPS",
        tracking_number: "9400111899223197428490",
        tracking_url: "https://tools.usps.com/track?x=1",
        shipped_at: ~U[2026-10-10 12:00:00Z]
      })
      |> Repo.insert!()

    {shown, fat_cols} =
      Ysc.QueryCounter.with_query_counter(
        fn -> Orders.get_user_order(user, order.id) end,
        pattern:
          ~r/printful_order_id|printful_shipment_id|upload_data|content_hash|hashed_password|board_bio|raw_details/i,
        caller_pids: [self()]
      )

    assert shown.id == order.id
    assert shown.address1 == "1 Market St"
    assert shown.payment_intent_id == "pi_receipt"
    assert is_nil(shown.printful_order_id)
    refute Ecto.assoc_loaded?(shown.user)
    refute Ecto.assoc_loaded?(shown.event)
    refute Ecto.assoc_loaded?(shown.granted_by)
    item = Enum.find(shown.items, &(&1.variant_id == tee.id))
    assert Money.equal?(item.unit_price, Money.new(:USD, "25"))
    assert item.variant.image.id == image.id
    assert is_nil(item.variant.image.upload_data)
    assert [%{id: shipment_id, carrier: "USPS"}] = shown.shipments
    assert shipment_id == shipment.id
    assert is_nil(hd(shown.shipments).printful_shipment_id)
    assert fat_cols == 0
  end

  test "get_order_for_email loads email fields and omits Printful ids and users.*",
       %{user: user, lines: lines, tee: tee} do
    image =
      image_fixture(%{
        upload_data: %{"original" => "fat-json"},
        content_hash: "abc123"
      })

    tee |> Ecto.Changeset.change(image_id: image.id) |> Repo.update!()

    {:ok, order} = create(user, lines)

    order
    |> Ecto.Changeset.change(%{
      status: :shipped,
      payment_intent_id: "pi_email",
      printful_order_id: 90_002
    })
    |> Repo.update!()

    shipment =
      %Ysc.Merch.Shipment{}
      |> Ysc.Merch.Shipment.changeset(%{
        order_id: order.id,
        printful_shipment_id: 91_002,
        carrier: "USPS",
        tracking_number: "9400111899223197428490",
        tracking_url: "https://tools.usps.com/track?x=1",
        shipped_at: ~U[2026-10-10 12:00:00Z]
      })
      |> Repo.insert!()

    {shown, fat_cols} =
      Ysc.QueryCounter.with_query_counter(
        fn -> Orders.get_order_for_email(order.id) end,
        pattern:
          ~r/printful_order_id|printful_shipment_id|printful_sync_variant_id|upload_data|content_hash|hashed_password|board_bio|raw_details/i,
        caller_pids: [self()]
      )

    assert shown.id == order.id
    assert shown.address1 == "1 Market St"
    assert shown.email == user.email
    assert shown.payment_intent_id == "pi_email"
    assert shown.user.id == user.id
    assert shown.user.email == user.email
    assert shown.user.first_name == user.first_name
    assert is_nil(shown.user.hashed_password)
    assert is_nil(shown.printful_order_id)
    item = Enum.find(shown.items, &(&1.variant_id == tee.id))
    assert Money.equal?(item.unit_price, Money.new(:USD, "25"))
    assert item.variant.image.id == image.id
    assert is_nil(item.variant.image.upload_data)
    assert is_nil(item.variant.printful_sync_variant_id)
    assert Ecto.assoc_loaded?(item.variant.product)
    assert [%{id: shipment_id, carrier: "USPS"}] = shown.shipments
    assert shipment_id == shipment.id
    assert is_nil(hd(shown.shipments).printful_shipment_id)
    assert fat_cols == 0

    assert Orders.get_order_for_email(Ecto.ULID.generate()) == nil
    assert Orders.get_order_for_email("garbage") == nil

    assert Orders.get_order_for_email_by_payment_intent("pi_email").id ==
             order.id

    assert Orders.get_order_for_email_by_payment_intent("pi_missing") == nil
  end

  test "get_order_for_email slims granted_by and event for club-paid orders" do
    admin =
      user_fixture(%{
        role: "admin",
        first_name: "Lars",
        last_name: "Nilsson",
        board_bio: "fat bio"
      })

    member = user_fixture(%{first_name: "Astrid", last_name: "Berg"})
    event = event_fixture()

    order =
      admin_order_fixture(admin, %{
        user_id: member.id,
        event_id: event.id,
        purpose: "Happy hour giveaway",
        estimated_cost: Money.new(:USD, "118.40")
      })

    {shown, fat_cols} =
      Ysc.QueryCounter.with_query_counter(
        fn -> Orders.get_order_for_email!(order.id) end,
        pattern: ~r/hashed_password|board_bio|raw_details|printful_order_id/i,
        caller_pids: [self()]
      )

    assert shown.kind == :admin_comp
    assert shown.purpose == "Happy hour giveaway"
    assert Money.equal?(shown.estimated_cost, Money.new(:USD, "118.40"))
    assert shown.granted_by.id == admin.id
    assert shown.granted_by.email == admin.email
    assert shown.granted_by.last_name == "Nilsson"
    assert is_nil(shown.granted_by.hashed_password)
    assert is_nil(shown.granted_by.board_bio)
    assert shown.user.id == member.id
    assert shown.event.id == event.id
    assert shown.event.title == event.title
    assert is_nil(shown.event.raw_details)
    assert fat_cols == 0
  end

  test "list_user_orders hides pending checkouts", %{user: user, lines: lines} do
    {:ok, order} = create(user, lines)
    assert Orders.list_user_orders(user) == []

    order |> Ecto.Changeset.change(status: :paid) |> Repo.update!()
    assert [%Order{id: id}] = Orders.list_user_orders(user)
    assert id == order.id
  end

  test "list_user_orders omits addresses, Printful ids, and image upload_data",
       %{user: user, lines: lines, tee: tee} do
    image =
      image_fixture(%{
        upload_data: %{"original" => "fat-json"},
        content_hash: "abc123"
      })

    tee |> Ecto.Changeset.change(image_id: image.id) |> Repo.update!()

    {:ok, order} = create(user, lines)
    order |> Ecto.Changeset.change(status: :paid) |> Repo.update!()

    {listed, fat_cols} =
      Ysc.QueryCounter.with_query_counter(
        fn -> Orders.list_user_orders(user) end,
        pattern:
          ~r/address1|payment_intent_id|printful_order_id|upload_data|content_hash|hashed_password/i,
        caller_pids: [self()]
      )

    [shown] = listed
    assert shown.id == order.id
    assert shown.reference_id
    assert is_nil(shown.address1)
    assert is_nil(shown.payment_intent_id)
    item = Enum.find(shown.items, &(&1.variant_id == tee.id))
    assert item.variant.image.id == image.id
    assert is_nil(item.variant.image.upload_data)
    assert fat_cols == 0
  end

  test "cancel_pending only cancels pending orders", %{user: user, lines: lines} do
    {:ok, order} = create(user, lines)
    assert :ok = Orders.cancel_pending(order, "abandoned")
    canceled = Orders.get_order!(order.id)
    assert canceled.status == :canceled
    assert canceled.failure_reason == "abandoned"
    assert canceled.canceled_at

    assert {:error, :not_pending} = Orders.cancel_pending(order)

    {:ok, other} = create(user, lines)
    other |> Ecto.Changeset.change(status: :paid) |> Repo.update!()
    assert {:error, :not_pending} = Orders.cancel_pending(other)
    assert Orders.get_order!(other.id).status == :paid
  end

  test "attach_payment_intent only works while pending", %{
    user: user,
    lines: lines
  } do
    {:ok, order} = create(user, lines)

    assert {:ok, %Order{payment_intent_id: "pi_1"}} =
             Orders.attach_payment_intent(order, "pi_1")

    assert %Order{id: id} = Orders.get_order_by_payment_intent("pi_1")
    assert id == order.id

    paid = order |> Ecto.Changeset.change(status: :paid) |> Repo.update!()
    assert {:error, :not_pending} = Orders.attach_payment_intent(paid, "pi_2")
  end

  test "attach_payment_intent refuses a stale pending struct after cancel", %{
    user: user,
    lines: lines
  } do
    {:ok, order} = create(user, lines)
    assert :ok = Orders.cancel_pending(order, "Superseded by new checkout")

    assert {:error, :not_pending} =
             Orders.attach_payment_intent(order, "pi_stale")

    canceled = Orders.get_order!(order.id)
    assert canceled.status == :canceled
    assert canceled.payment_intent_id == nil
  end

  test "preload_payment/1 loads the payment an order was paid with", %{
    user: user,
    lines: lines
  } do
    {:ok, order} = create(user, lines)
    payment = Ysc.LedgersFixtures.payment_fixture(%{user_id: user.id})

    order =
      order
      |> Ecto.Changeset.change(payment_id: payment.id)
      |> Ysc.Repo.update!()

    bare = Ysc.Repo.get!(Order, order.id)
    refute Ecto.assoc_loaded?(bare.payment)

    assert %{payment: %{id: id}} = Orders.preload_payment(bare)
    assert id == payment.id
  end
end
