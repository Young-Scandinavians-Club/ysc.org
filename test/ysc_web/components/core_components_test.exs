defmodule YscWeb.CoreComponentsTest do
  use YscWeb.ConnCase, async: true
  use Phoenix.Component

  import Phoenix.LiveViewTest, only: [rendered_to_string: 1]
  import YscWeb.CoreComponents

  describe "upload_dropzone_empty_state/1" do
    test "renders default placeholder copy and formats" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.upload_dropzone_empty_state />
        """)

      assert html =~ "hero-cloud-arrow-up"
      assert html =~ "Click to upload"
      assert html =~ "drag and drop"
      assert html =~ "SVG, PNG, JPG, JPEG or GIF"
      assert html =~ "pt-5 pb-6"
      assert html =~ "mb-4"
    end

    test "compact size uses tighter spacing" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.upload_dropzone_empty_state
          size={:compact}
          formats="PNG, JPG, JPEG, GIF or WebP"
        />
        """)

      assert html =~ "pt-3 pb-4"
      assert html =~ "mb-3"
      assert html =~ "PNG, JPG, JPEG, GIF or WebP"
      refute html =~ "SVG, PNG, JPG, JPEG or GIF"
    end

    test "merges custom class onto container" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.upload_dropzone_empty_state class="custom-dropzone" id="drop-hint" />
        """)

      assert html =~ ~s(id="drop-hint")
      assert html =~ "custom-dropzone"
    end
  end

  describe "upload_dropzone_label_class/1" do
    test "returns default dashed label classes" do
      classes = upload_dropzone_label_class()

      assert Enum.join(classes, " ") =~ "border-dashed"
      assert Enum.join(classes, " ") =~ "min-h-72"
    end

    test "accepts custom min height" do
      classes = upload_dropzone_label_class(min_height: "min-h-52")

      assert Enum.join(classes, " ") =~ "min-h-52"
      refute Enum.join(classes, " ") =~ "min-h-72"
    end
  end

  describe "upload_error/1" do
    test "renders default upload error with icon" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.upload_error error={:too_large} />
        """)

      assert html =~ "hero-exclamation-circle"
      assert html =~ "Too large"
      assert html =~ "text-red-600"
      refute html =~ "alert-danger"
    end

    test "alert? adds admin alert classes" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.upload_error error={:not_accepted} variant={:admin} alert? />
        """)

      assert html =~ "alert-danger"
      assert html =~ "unacceptable file type"
    end

    test "variant selects context-specific copy" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.upload_error error={:too_large} variant={:avatar} />
        """)

      assert html =~ "Image must be under 10 MB"
    end
  end

  describe "confirmation_header/1" do
    test "renders success eyebrow, title, copy, and reference" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.confirmation_header
          id="order-confirmation-header"
          variant={:success}
          eyebrow="Order Confirmed"
          title="See you at the event, Astrid!"
          reference_label="Order number"
          reference="YSC-ORD-1"
        >
          Your tickets for <strong>Midsummer</strong> are confirmed.
        </.confirmation_header>
        """)

      assert html =~ ~s(id="order-confirmation-header")
      assert html =~ "hero-check-circle-solid"
      assert html =~ "text-green-600"
      assert html =~ "type-eyebrow"
      assert html =~ "type-display"
      assert html =~ "Order Confirmed"
      assert html =~ "See you at the event, Astrid!"
      assert html =~ "Your tickets for"
      assert html =~ "Midsummer"
      assert html =~ "are confirmed."
      assert html =~ "Order number"
      assert html =~ "YSC-ORD-1"
      assert html =~ "font-mono"
      refute html =~ "hero-x-circle"
      refute html =~ "text-red-600"
    end

    test "renders cancelled variant with red status icon" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.confirmation_header
          id="booking-receipt-header"
          variant={:cancelled}
          eyebrow="Booking Cancelled"
          title="Booking Cancelled"
          reference_label="Booking Reference"
          reference="YSC-BK-9"
          class="custom-header"
        >
          Your booking at <strong>Lake Tahoe</strong> has been cancelled.
        </.confirmation_header>
        """)

      assert html =~ ~s(id="booking-receipt-header")
      assert html =~ "custom-header"
      assert html =~ "hero-x-circle"
      assert html =~ "text-red-600"
      assert html =~ "Booking Cancelled"
      assert html =~ "Lake Tahoe"
      assert html =~ "has been cancelled."
      assert html =~ "Booking Reference"
      assert html =~ "YSC-BK-9"
      refute html =~ "hero-check-circle-solid"
      refute html =~ "text-green-600"
    end
  end

  describe "back/1" do
    test "renders the padded button variant by default" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.back navigate="/posts">Back to posts</.back>
        """)

      assert html =~ ~s(href="/posts")
      assert html =~ "Back to posts"
      assert html =~ "hero-arrow-left-solid"
      assert html =~ "hover:bg-zinc-100"
      refute html =~ "hero-arrow-left "
    end

    test "renders the inline variant used above page titles" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.back
          id="membership-report-back"
          navigate="/admin/memberships"
          variant={:inline}
          class="mb-2"
        >
          Memberships
        </.back>
        """)

      assert html =~ ~s(id="membership-report-back")
      assert html =~ ~s(href="/admin/memberships")
      assert html =~ "Memberships"
      assert html =~ "hero-arrow-left"
      assert html =~ "inline-flex items-center gap-1"
      assert html =~ "text-zinc-500"
      assert html =~ "mb-2"
      refute html =~ "hero-arrow-left-solid"
      refute html =~ "hover:bg-zinc-100"
    end
  end

  describe "upload_entry_preview/1" do
    defp upload_preview_entry(attrs \\ []) do
      struct!(
        %Phoenix.LiveView.UploadEntry{
          ref: "0",
          upload_ref: "phx-upload",
          client_name: "cabin.jpg",
          client_type: "image/jpeg",
          valid?: true
        },
        attrs
      )
    end

    test "renders cancel overlay, live preview, and caption" do
      assigns = %{entry: upload_preview_entry()}

      html =
        rendered_to_string(~H"""
        <.upload_entry_preview
          entry={@entry}
          cancel="cancel-upload"
          preview_class="group-hover:blur-sm h-[120px] w-[120px]"
          figure_class="w-28 group relative"
        />
        """)

      assert html =~ ~s(aria-label="cancel")
      assert html =~ ~s(phx-click="cancel-upload")
      assert html =~ ~s(phx-value-ref="0")
      assert html =~ "hero-x-circle"
      assert html =~ "group-hover:blur-sm"
      assert html =~ "h-[120px]"
      assert html =~ "w-28 group relative"
      assert html =~ "data-phx-hook=\"Phoenix.LiveImgPreview\""
      assert html =~ "cabin.jpg"
      assert html =~ "<figcaption"
      refute html =~ "upload-entry__cancel"
    end

    test "omits caption and forwards phx-target plus button class" do
      assigns = %{entry: upload_preview_entry(client_name: "cover.webp")}

      html =
        rendered_to_string(~H"""
        <.upload_entry_preview
          entry={@entry}
          cancel="cancel"
          caption?={false}
          preview_class="group-hover:blur-sm h-80 w-full"
          button_class="upload-entry__cancel w-full"
          phx-target="1"
        />
        """)

      refute html =~ "<figcaption"
      refute html =~ "cover.webp"
      assert html =~ "upload-entry__cancel"
      assert html =~ ~s(phx-click="cancel")
      assert html =~ ~s(phx-target="1")
      assert html =~ "h-80 w-full"
    end
  end

  describe "at_glance_grid/1 and at_glance_stat/1" do
    test "renders responsive grid with blue accent stat tiles" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.at_glance_grid>
          <.at_glance_stat
            icon="🛏️"
            label="Capacity"
            value="17 Guests"
            detail="7 Bedrooms"
          />
        </.at_glance_grid>
        """)

      assert html =~ "grid grid-cols-2 lg:grid-cols-4 gap-4 mb-12"
      assert html =~ "hover:border-blue-200"
      assert html =~ "bg-blue-50"
      assert html =~ "Capacity"
      assert html =~ "17 Guests"
      assert html =~ "7 Bedrooms"
    end

    test "renders teal accent styling" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.at_glance_stat
          accent={:teal}
          icon="⚓"
          label="Dock"
          value="100-Foot Private"
          detail="Boat mooring & swimming"
        />
        """)

      assert html =~ "hover:border-teal-200"
      assert html =~ "bg-teal-50"
      assert html =~ "Dock"
      assert html =~ "100-Foot Private"
      assert html =~ "Boat mooring &amp; swimming"
    end

    test "omits detail line when not provided" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.at_glance_stat icon="🔥" label="Features" value="Wood Fireplace" />
        """)

      assert html =~ "Features"
      assert html =~ "Wood Fireplace"
      refute html =~ "text-xs text-zinc-500 text-center mt-1"
    end

    test "merges custom class onto stat tile" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.at_glance_stat
          icon="🛶"
          label="Summer"
          value="Kayaks"
          class="custom-stat"
        />
        """)

      assert html =~ "custom-stat"
    end
  end

  describe "icon_heading/1" do
    test "renders an emoji heading at the default size" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.icon_heading id="nearby-heading" icon="🏔️">
          Nearby Destinations
        </.icon_heading>
        """)

      assert html =~ ~s(id="nearby-heading")
      assert html =~ "text-xl"
      assert html =~ "text-zinc-900"
      assert html =~ "mb-4"
      assert html =~ "🏔️"
      assert html =~ "Nearby Destinations"
      refute html =~ "text-2xl"
    end

    test "renders a large heading with custom spacing" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.icon_heading icon="🌲" size={:lg} class="text-zinc-900 mb-6">
          About the Cabin
        </.icon_heading>
        """)

      assert html =~ "text-2xl"
      assert html =~ "mb-6"
      assert html =~ "🌲"
      assert html =~ "About the Cabin"
    end

    test "renders a custom leading icon via the leading slot" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.icon_heading id="policies-heading" class="text-zinc-900 mb-6">
          <:leading>
            <.icon name="hero-document-text" class="w-6 h-6" />
          </:leading>
          Booking Policies
        </.icon_heading>
        """)

      assert html =~ ~s(id="policies-heading")
      assert html =~ "hero-document-text"
      assert html =~ "Booking Policies"
    end
  end

  describe "nearby_destination_list/1" do
    test "renders destination rows with blue travel-time pills by default" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.nearby_destination_list id="tahoe-nearby-destinations">
          <:destination icon="⛷️" name="Palisades Tahoe" minutes={20} />
          <:destination icon="❄️" name="Northstar Ski Resort" minutes={30} />
        </.nearby_destination_list>
        """)

      assert html =~ ~s(id="tahoe-nearby-destinations")
      assert html =~ ~s(id="tahoe-nearby-destinations-0")
      assert html =~ ~s(id="tahoe-nearby-destinations-1")
      assert html =~ "Palisades Tahoe"
      assert html =~ "Northstar Ski Resort"
      assert html =~ "20 MINS"
      assert html =~ "30 MINS"
      assert html =~ "bg-blue-100"
      assert html =~ "text-blue-700"
      refute html =~ "bg-teal-100"
    end

    test "renders teal travel-time pills" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.nearby_destination_list id="clear-lake-nearby-destinations" accent={:teal}>
          <:destination icon="🍷" name="Red Hills Wineries" minutes={10} />
        </.nearby_destination_list>
        """)

      assert html =~ "Red Hills Wineries"
      assert html =~ "10 MINS"
      assert html =~ "bg-teal-100"
      assert html =~ "text-teal-700"
      refute html =~ "bg-blue-100"
    end
  end

  describe "cabin_showcase/1" do
    test "renders a Tahoe-style showcase with blue accent and right-side image" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.cabin_showcase
          id="home-cabin-tahoe"
          location="Lake Tahoe, CA"
          title="The Alpine Retreat"
          navigate="/bookings/tahoe"
          cta="Learn More About Tahoe"
          image_src="/images/tahoe/tahoe_cabin_main.webp"
          image_srcset="/images/tahoe/tahoe_cabin_main-480.webp 480w"
          image_sizes="100vw"
          image_alt="Lake Tahoe Cabin"
        >
          Ski in winter and cozy <em>hygge</em>
          evenings.
          <:feature>Minutes from world-class ski resorts</:feature>
          <:feature>
            Member-only rates: <strong>$45.00 / night</strong>
          </:feature>
        </.cabin_showcase>
        """)

      assert html =~ ~s(id="home-cabin-tahoe")
      assert html =~ ~s(id="home-cabin-tahoe-cta")
      assert html =~ ~s(id="home-cabin-tahoe-image")
      assert html =~ ~s(href="/bookings/tahoe")
      assert html =~ "Learn More About Tahoe"
      assert html =~ "The Alpine Retreat"
      assert html =~ "Lake Tahoe, CA"
      assert html =~ "bg-blue-50"
      assert html =~ "text-blue-700"
      assert html =~ "hover:bg-blue-700"
      assert html =~ "lg:order-2"
      assert html =~ "lg:order-1"
      assert html =~ "hygge"
      assert html =~ "Minutes from world-class ski resorts"
      assert html =~ "$45.00 / night"
      assert html =~ ~s(alt="Lake Tahoe Cabin")
      refute html =~ "bg-emerald-50"
      refute html =~ "hover:bg-emerald-700"
    end

    test "renders a Clear Lake-style showcase with emerald accent and left-side image" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.cabin_showcase
          id="home-cabin-clear-lake"
          location="Clear Lake, CA"
          title="The Waterfront Sanctuary"
          navigate="/bookings/clear-lake"
          cta="Learn More About Clear Lake"
          image_src="/images/clear_lake/clear_lake_dock.webp"
          image_srcset="/images/clear_lake/clear_lake_dock-480.webp 480w"
          image_sizes="100vw"
          image_alt="Clear Lake Cabin"
          accent={:emerald}
          image_side={:left}
        >
          Our social heart since 1963.
          <:feature>Private dock access for swimming & boating</:feature>
        </.cabin_showcase>
        """)

      assert html =~ ~s(id="home-cabin-clear-lake")
      assert html =~ ~s(id="home-cabin-clear-lake-cta")
      assert html =~ ~s(href="/bookings/clear-lake")
      assert html =~ "Learn More About Clear Lake"
      assert html =~ "The Waterfront Sanctuary"
      assert html =~ "bg-emerald-50"
      assert html =~ "text-emerald-700"
      assert html =~ "hover:bg-emerald-700"
      assert html =~ "Private dock access"
      refute html =~ "lg:order-2"
      refute html =~ "hover:bg-blue-700"
    end
  end

  describe "booking_card/1" do
    defp booking_fixture_map(attrs) do
      today = Date.utc_today()

      Map.merge(
        %{
          id: "bk-1",
          reference_id: "BK-REF-1",
          property: :tahoe,
          booking_mode: :room,
          checkin_date: Date.add(today, 10),
          checkout_date: Date.add(today, 12)
        },
        attrs
      )
    end

    test "upcoming stay gets a soft-tinted stub and links to the receipt" do
      assigns = %{booking: booking_fixture_map(%{})}

      html =
        rendered_to_string(~H"""
        <.booking_card id="bc-1" booking={@booking} detail="2 Guests • Room 1" />
        """)

      assert html =~ ~s(id="bc-1")
      assert html =~ ~s(href="/bookings/bk-1/receipt")
      assert html =~ "Lake Tahoe"
      assert html =~ "BK-REF-1"
      assert html =~ "2 Guests • Room 1"
      assert html =~ "bg-blue-50"
      refute html =~ "bg-blue-700"
    end

    test "stay in progress turns the stub solid and uses the accent" do
      today = Date.utc_today()

      assigns = %{
        booking:
          booking_fixture_map(%{
            property: :clear_lake,
            checkin_date: Date.add(today, -2),
            checkout_date: Date.add(today, 2)
          })
      }

      html =
        rendered_to_string(~H"""
        <.booking_card id="bc-2" booking={@booking} accent={:teal} />
        """)

      assert html =~ "Clear Lake"
      assert html =~ "Currently staying"
      assert html =~ "bg-teal-700"
      refute html =~ "bg-teal-50"
    end

    test "buyout bookings are badged" do
      assigns = %{booking: booking_fixture_map(%{booking_mode: :buyout})}

      html =
        rendered_to_string(~H"""
        <.booking_card id="bc-3" booking={@booking} />
        """)

      assert html =~ "Entire cabin"
    end
  end

  describe "quick_action_card/1" do
    test "renders a Tahoe booking shortcut with a tinted icon and no well" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.quick_action_card
          id="home-quick-action-tahoe"
          navigate="/bookings/tahoe"
          icon="hero-home"
          title="Lake Tahoe"
          subtitle="Book a stay"
        />
        """)

      assert html =~ ~s(id="home-quick-action-tahoe")
      assert html =~ ~s(href="/bookings/tahoe")
      assert html =~ "Lake Tahoe"
      assert html =~ "Book a stay"
      assert html =~ "hero-home"
      assert html =~ "text-blue-600"
      refute html =~ ~s(bg-blue-50 )
      refute html =~ "snap-center"
    end

    test "colours the icon by tone" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.quick_action_card
          id="home-quick-action-clear-lake"
          navigate="/bookings/clear-lake"
          icon="hero-sun"
          tone={:emerald}
          title="Clear Lake"
          subtitle="Book a stay"
        />
        <.quick_action_card
          id="home-quick-action-expenses"
          navigate="/expensereports"
          icon="hero-receipt-refund"
          tone={:violet}
          title="Expenses"
          subtitle="View reports"
        />
        <.quick_action_card
          id="home-quick-action-settings"
          navigate="/users/settings"
          icon="hero-cog-6-tooth"
          title="Settings"
          subtitle="Preferences"
        />
        """)

      assert html =~ ~s(id="home-quick-action-clear-lake")
      assert html =~ ~s(id="home-quick-action-expenses")
      assert html =~ ~s(id="home-quick-action-settings")
      assert html =~ "hero-receipt-refund"
      assert html =~ "hero-cog-6-tooth"
      assert html =~ "text-emerald-600"
      assert html =~ "text-violet-600"
      refute html =~ "bg-emerald-50"
      refute html =~ "bg-orange-50"
    end
  end

  describe "step_heading/1" do
    test "renders a numbered Tahoe step heading" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.step_heading id="booking-step-mode" step={1} class="mb-4">
          Choose Booking Type
        </.step_heading>
        """)

      assert html =~ ~s(id="booking-step-mode")
      assert html =~ "text-lg"
      assert html =~ "mb-4"
      assert html =~ "bg-blue-600"
      assert html =~ "text-white"
      assert html =~ "1"
      assert html =~ "Choose Booking Type"
    end

    test "renders a teal Clear Lake step heading" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.step_heading id="booking-step-stay-details" step={2} accent={:teal}>
          Stay Details
        </.step_heading>
        """)

      assert html =~ ~s(id="booking-step-stay-details")
      assert html =~ "bg-teal-600"
      assert html =~ "2"
      assert html =~ "Stay Details"
      refute html =~ "bg-blue-600"
    end
  end

  describe "oauth_button/1" do
    test "renders Google sign-in button with brand icon and phx-click" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.oauth_button
          provider={:google}
          label="Sign in with Google"
          phx-click="sign_in_with_google"
        />
        """)

      assert html =~ "Sign in with Google"
      assert html =~ ~s(phx-click="sign_in_with_google")
      assert html =~ ~s(fill="#4285F4")
      assert html =~ "border-zinc-300"
    end

    test "renders Facebook continue button with phx-target" do
      assigns = %{myself: "reauth-1"}

      html =
        rendered_to_string(~H"""
        <.oauth_button
          provider={:facebook}
          label="Continue with Facebook"
          phx-click="reauth_with_facebook"
          phx-target={@myself}
        />
        """)

      assert html =~ "Continue with Facebook"
      assert html =~ ~s(phx-click="reauth_with_facebook")
      assert html =~ ~s(phx-target="reauth-1")
      assert html =~ ~s(fill="#1877F2")
    end
  end

  describe "dropdown/1" do
    test "uses JS.toggle on button and hide on wrapper click-away" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.dropdown id="test-dropdown">
          <:button_block>Menu</:button_block>
          <ul>
            <li>Item</li>
          </ul>
        </.dropdown>
        """)

      document = LazyHTML.from_fragment(html)

      assert [_wrapper] =
               LazyHTML.filter(document, "div.relative[phx-click-away]")
               |> Enum.to_list()

      assert LazyHTML.filter(document, "div#test-dropdown[phx-click-away]")
             |> Enum.empty?()

      button = LazyHTML.query_by_id(document, "test-dropdownLink")
      assert LazyHTML.attribute(button, "aria-expanded") == ["false"]
      assert hd(LazyHTML.attribute(button, "phx-click")) =~ "toggle"
    end
  end

  describe "callout/1" do
    test "renders default warning callout" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout type="warning">
          Development mode: photos are saved locally.
        </.callout>
        """)

      assert html =~ "border-amber-200"
      assert html =~ "bg-amber-50"
      assert html =~ "Development mode: photos are saved locally."
    end

    test "renders error callout with icon and title" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout type="error" icon="hero-exclamation-triangle" role="alert">
          <:title>We couldn't upload everything</:title>
          File is too large.
        </.callout>
        """)

      assert html =~ "hero-exclamation-triangle"
      assert html =~ "We couldn't upload everything"
      assert html =~ "File is too large."
      assert html =~ ~s(role="alert")
    end

    test "renders banner layout with actions slot" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout
          type="info"
          layout="banner"
          icon="hero-question-mark-circle"
          id="help-banner"
        >
          <:title>Volunteer guides</:title>
          Step-by-step help for posts, events, newsletters, media, and check-in.
          <:actions>
            <a href="/admin/help">Open Help</a>
          </:actions>
        </.callout>
        """)

      assert html =~ ~s(id="help-banner")
      assert html =~ "hero-question-mark-circle"
      assert html =~ "Volunteer guides"
      assert html =~ "Open Help"
      assert html =~ "items-center justify-between"
    end

    test "merges custom class onto container" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout type="neutral" class="p-6 custom-callout">
          Neutral notice.
        </.callout>
        """)

      assert html =~ "custom-callout"
      assert html =~ "border-zinc-200"
      assert html =~ "Neutral notice."
    end

    test "warning callout with title can hold a resume link" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout
          type="warning"
          icon="hero-exclamation-triangle"
          id="pending-email-notice"
        >
          <:title>Email verification pending</:title>
          <p>
            You have a pending email change to <strong>new@example.com</strong>.
          </p>
          <a href="/users/settings/email-verification">Resume verification</a>
        </.callout>
        """)

      assert html =~ ~s(id="pending-email-notice")
      assert html =~ "hero-exclamation-triangle"
      assert html =~ "border-amber-200"
      assert html =~ "bg-amber-50"
      assert html =~ "Email verification pending"
      assert html =~ "new@example.com"
      assert html =~ "Resume verification"
    end

    test "compact error callout tightens padding" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout
          id="modification-preview-error"
          type="error"
          role="alert"
          size="compact"
        >
          Total room capacity is 4.
        </.callout>
        """)

      assert html =~ ~s(id="modification-preview-error")
      assert html =~ ~s(role="alert")
      assert html =~ "p-3"
      assert html =~ "text-xs"
      assert html =~ "border-red-200"
      assert html =~ "bg-red-50"
      assert html =~ "Total room capacity is 4."
    end

    test "success callout with icon and title" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.callout
          id="modification-payment-success"
          type="success"
          icon="hero-check-circle"
        >
          <:title>Payment successful</:title>
          We're saving your booking changes.
        </.callout>
        """)

      assert html =~ ~s(id="modification-payment-success")
      assert html =~ "hero-check-circle"
      assert html =~ "border-green-200"
      assert html =~ "bg-green-50"
      assert html =~ "Payment successful"
      assert html =~ "We're saving your booking changes."
    end

    test "error callout with title can hold a problem list" do
      assigns = %{problems: ["Name can't be blank", "Add at least one item"]}

      html =
        rendered_to_string(~H"""
        <.callout id="order-problems" type="error" role="alert">
          <:title>Fix these to continue:</:title>
          <ul>
            <li :for={problem <- @problems}>{problem}</li>
          </ul>
        </.callout>
        """)

      assert html =~ ~s(id="order-problems")
      assert html =~ ~s(role="alert")
      assert html =~ "border-red-200"
      assert html =~ "bg-red-50"
      assert html =~ "Fix these to continue:"
      assert html =~ "Name can&#39;t be blank"
      assert html =~ "Add at least one item"
    end
  end

  describe "scheduled_plan_change_notice/1" do
    test "renders owner copy, date, and cancel action" do
      assigns = %{
        info: %{
          target_plan: :single,
          effective_date: ~U[2026-12-15 08:00:00Z]
        }
      }

      html =
        rendered_to_string(~H"""
        <.scheduled_plan_change_notice
          info={@info}
          timezone="America/Los_Angeles"
        />
        """)

      assert html =~ ~s(id="scheduled-downgrade-notice")
      assert html =~ ~s(data-testid="scheduled-downgrade-notice")
      assert html =~ "hero-arrow-trending-down"
      assert html =~ "Membership change scheduled"
      assert html =~ "Your membership will change to"
      assert html =~ "Single"
      assert html =~ "on <strong>"
      assert html =~ "December 15, 2026"
      assert html =~ "until then"
      assert html =~ ~s(id="cancel-scheduled-downgrade-btn")
      assert html =~ ~s(phx-click="cancel-scheduled-downgrade")
      assert html =~ "Keep my current membership"
      refute html =~ "Plan change scheduled"
      refute html =~ "Keep my current plan"
      assert html =~ "will not switch on the date shown above"
      refute html =~ "family membership"
      refute html =~ "after <strong>"
      refute html =~ "until that date"
    end

    test "renders family copy with primary member name" do
      assigns = %{
        info: %{
          target_plan: :single,
          effective_date: ~D[2026-12-20]
        },
        primary: %{first_name: "Ada", last_name: "Lovelace"}
      }

      html =
        rendered_to_string(~H"""
        <.scheduled_plan_change_notice
          info={@info}
          timezone="America/Los_Angeles"
          family?={true}
          primary_user={@primary}
        />
        """)

      assert html =~ "The membership from"
      assert html =~ "Ada"
      assert html =~ "Lovelace"
      assert html =~ "will change to"
      assert html =~ "on <strong>"
      assert html =~ "December 20, 2026"
      assert html =~ "until then"
      refute html =~ "Your membership will change to"
      refute html =~ "after <strong>"
      refute html =~ "until that date"
    end

    test "renders family copy without a primary user" do
      assigns = %{
        info: %{
          target_plan: :family,
          effective_date: ~D[2027-01-05]
        }
      }

      html =
        rendered_to_string(~H"""
        <.scheduled_plan_change_notice
          info={@info}
          timezone="America/Los_Angeles"
          family?={true}
        />
        """)

      assert html =~ "Your family membership will change to"
      assert html =~ "Family"
      assert html =~ "on <strong>"
      assert html =~ "January 05, 2027"
      assert html =~ "until then"
      refute html =~ "after <strong>"
      refute html =~ "until that date"
    end
  end

  describe "booking_cancel_modal/1" do
    test "renders modal chrome, reason form, and refund slot" do
      assigns = %{reason: "Weather"}

      html =
        rendered_to_string(~H"""
        <.booking_cancel_modal cancel_reason={@reason}>
          <.callout type="warning" id="cancel-no-refund-notice">
            <:title>No refund available</:title>
            You may still cancel, but you will not receive a refund.
          </.callout>
        </.booking_cancel_modal>
        """)

      assert html =~ ~s(id="cancel-booking-modal")
      assert html =~ ~s(id="cancel-booking-modal-title")
      assert html =~ ~s(id="cancel-booking-form")
      assert html =~ ~s(id="cancel-no-refund-notice")
      assert html =~ "Cancel this booking? This can't be undone."
      assert html =~ "No refund available"
      assert html =~ "You may still cancel, but you will not receive a refund."
      assert html =~ "Cancellation Reason (Optional)"
      assert html =~ "Weather"
      assert html =~ "Keep Booking"
      assert html =~ ~s(phx-click="hide-cancel-modal")
      assert html =~ ~s(phx-submit="confirm-cancel")
    end

    test "omits refund slot markup when empty" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.booking_cancel_modal />
        """)

      refute html =~ "cancel-no-refund-notice"
      refute html =~ "No refund available"
      assert html =~ ~s(id="cancel-booking-form")
      assert html =~ "Keep Booking"
    end
  end

  describe "numbered_badge/1" do
    test "renders a small info marker by default" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.numbered_badge id="step-1">1</.numbered_badge>
        """)

      assert html =~ ~s(id="step-1")
      assert html =~ "w-6 h-6"
      assert html =~ "bg-blue-100"
      assert html =~ "text-blue-600"
      assert html =~ "1"
    end

    test "renders a medium success marker" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.numbered_badge size={:md} tone={:success}>2</.numbered_badge>
        """)

      assert html =~ "w-8 h-8"
      assert html =~ "bg-green-100"
      assert html =~ "text-green-600"
      assert html =~ "2"
      refute html =~ "bg-blue-100"
    end

    test "merges custom class onto the marker" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.numbered_badge class="ring-2 ring-blue-200">3</.numbered_badge>
        """)

      assert html =~ "ring-2 ring-blue-200"
      assert html =~ "3"
    end

    test "renders a filled blue marker" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.numbered_badge tone={:solid}>1</.numbered_badge>
        """)

      assert html =~ "bg-blue-600"
      assert html =~ "text-white"
      refute html =~ "bg-blue-100"
    end

    test "renders a filled teal marker" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.numbered_badge tone={:teal}>2</.numbered_badge>
        """)

      assert html =~ "bg-teal-600"
      assert html =~ "text-white"
      refute html =~ "bg-blue-100"
    end
  end

  describe "step_list/1" do
    test "numbers steps in slot order" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.step_list id="checkout-next-steps">
          <:step>Enter guest names</:step>
          <:step>Pay to confirm</:step>
        </.step_list>
        """)

      assert html =~ ~s(id="checkout-next-steps")
      assert html =~ ~s(id="checkout-next-steps-step-1")
      assert html =~ ~s(id="checkout-next-steps-step-2")
      assert html =~ "Enter guest names"
      assert html =~ "Pay to confirm"
      assert html =~ "1"
      assert html =~ "2"
    end

    test "skips hidden steps so remaining items stay sequential", context do
      # Read show_first? out of the (dynamically typed) test context instead of
      # assigning the `false` literal directly: the compiler's set-theoretic
      # type checker narrows a literal to the singleton type `false` and then
      # flags the slot's `:if={@show_first?}` branch as unreachable dead code.
      show_first? = Map.get(context, :show_first?, false)
      assigns = %{show_first?: show_first?}

      html =
        rendered_to_string(~H"""
        <.step_list id="filtered-steps">
          <:step :if={@show_first?}>Hidden first</:step>
          <:step>Visible second</:step>
        </.step_list>
        """)

      refute html =~ "Hidden first"
      assert html =~ "Visible second"
      assert html =~ ~s(id="filtered-steps-step-1")
      refute html =~ ~s(id="filtered-steps-step-2")
    end
  end

  describe "dropdown JS helpers" do
    test "toggle_dropdown/1 toggles visibility, aria-expanded, and dropdown-open class" do
      js = toggle_dropdown("#test-dropdown")
      ops = inspect(js.ops)

      assert ops =~ "aria-expanded"
      assert ops =~ "dropdown-open"
      assert ops =~ "toggle"
    end

    test "hide_dropdown/1 hides menu and resets aria-expanded and dropdown-open" do
      js = hide_dropdown("#test-dropdown")
      ops = inspect(js.ops)

      assert ops =~ "hide"
      assert ops =~ ~s|"aria-expanded", "false"|
      assert ops =~ "dropdown-open"
    end
  end

  describe "country_flag_colors/1" do
    test "returns Nordic flag palettes" do
      assert country_flag_colors("SE") == ["#006AA7", "#FECC00"]
      assert country_flag_colors("NO") == ["#BA0C2F", "#FFFFFF", "#00205B"]
      assert country_flag_colors("DK") == ["#C8102E", "#FFFFFF"]
      assert country_flag_colors("FI") == ["#003580", "#FFFFFF"]
      assert country_flag_colors("IS") == ["#02529C", "#FFFFFF", "#DC1E35"]
    end

    test "normalizes country codes and falls back to Sweden" do
      assert country_flag_colors(" no ") == country_flag_colors("NO")
      assert country_flag_colors("de") == country_flag_colors("SE")
      assert country_flag_colors(nil) == country_flag_colors("SE")
    end
  end

  describe "user_avatar_identity/1 and user_avatar_image/1" do
    test "badge variant renders country flag overlay and custom avatar URL" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.user_avatar_image
          country="NO"
          user_id="42"
          avatar_url="https://cdn.example.com/avatar.jpg"
          class="w-10 h-10"
        />
        """)

      assert html =~ "avatar-identity-badge"
      assert html =~ ~s(src="https://cdn.example.com/avatar.jpg")
      assert html =~ ~s(src="/images/flagicons/flags/1x1/no.svg")
      assert html =~ "w-10 h-10"
    end

    test "ring variant renders conic gradient from country colors" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.user_avatar_identity
          variant={:ring}
          country="FI"
          user_id="1"
          avatar_url="https://cdn.example.com/fi.jpg"
          class="w-12 h-12"
        />
        """)

      assert html =~ "avatar-identity-ring"
      assert html =~ "conic-gradient"
      assert html =~ "#003580"
      assert html =~ ~s(src="https://cdn.example.com/fi.jpg")
    end

    test "peek variant renders flag strip beside avatar" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.user_avatar_identity
          variant={:peek}
          country="DK"
          user_id="7"
          avatar_url="https://cdn.example.com/dk.jpg"
        />
        """)

      assert html =~ "avatar-identity-peek"
      assert html =~ ~s(src="/images/flagicons/flags/1x1/dk.svg")
      assert html =~ ~s(src="https://cdn.example.com/dk.jpg")
    end

    test "derives country from user struct when provided" do
      user = %{
        id: "01JTEST",
        email: "nordic@example.com",
        most_connected_country: "IS"
      }

      assigns = %{user: user}

      html =
        rendered_to_string(~H"""
        <.user_avatar_image user={@user} class="w-8 h-8" />
        """)

      assert html =~ ~s(src="/images/flagicons/flags/1x1/is.svg")
      assert html =~ "/images/default_avatars/"
    end
  end

  describe "submitting_as/1" do
    test "renders the signed-in member name, email, and default id" do
      assigns = %{
        user: %{
          id: "01JUSER",
          first_name: "ada",
          last_name: "lovelace",
          email: "ada@example.com",
          most_connected_country: "SE"
        }
      }

      html =
        rendered_to_string(~H"""
        <.submitting_as user={@user} />
        """)

      assert html =~ ~s(id="submitting-as")
      assert html =~ "Sending from your account"
      assert html =~ "Ada Lovelace"
      assert html =~ "ada@example.com"
    end

    test "renders extra inner-block content such as hidden fields" do
      assigns = %{
        user: %{
          id: "01JUSER",
          first_name: "Grace",
          last_name: "Hopper",
          email: "grace@example.com"
        }
      }

      html =
        rendered_to_string(~H"""
        <.submitting_as user={@user} id="volunteer-submitting-as">
          <input type="hidden" name="volunteer[name]" value="Grace Hopper" />
        </.submitting_as>
        """)

      assert html =~ ~s(id="volunteer-submitting-as")
      assert html =~ ~s(name="volunteer[name]")
      assert html =~ "Grace Hopper"
    end
  end

  describe "mailto_card/1" do
    test "renders a mailto link with title, description, icon, and address" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <.mailto_card
          id="contact-card-tahoe"
          email="tahoe@ysc.org"
          icon="hero-home-modern"
          title="Tahoe Cabin"
        >
          Questions about bookings or stays.
        </.mailto_card>
        """)

      assert html =~ ~s(id="contact-card-tahoe")
      assert html =~ ~s(href="mailto:tahoe@ysc.org")
      assert html =~ "Tahoe Cabin"
      assert html =~ "Questions about bookings or stays."
      assert html =~ "tahoe@ysc.org"
      assert html =~ "hero-home-modern"
    end
  end

  describe "checkbox_card/1" do
    test "renders an unchecked boolean checkbox card" do
      form = to_form(%{"interest_events" => "false"}, as: :volunteer)
      assigns = %{form: form}

      html =
        rendered_to_string(~H"""
        <.checkbox_card
          field={@form[:interest_events]}
          icon="hero-calendar"
          label="Events & Parties"
          description="Help organize banquets and social gatherings."
        />
        """)

      assert html =~ ~s(id="volunteer_interest_events")
      assert html =~ ~s(name="volunteer[interest_events]")
      assert html =~ ~s(value="false")
      assert html =~ ~s(value="true")
      assert html =~ "Events &amp; Parties"
      assert html =~ "Help organize banquets and social gatherings."
      assert html =~ "hero-calendar"

      assert html =~
               ~s(aria-label="Events &amp; Parties: Help organize banquets and social gatherings")

      refute html =~ ~r/<input[^>]*type="checkbox"[^>]*\bchecked\b/
    end

    test "marks the checkbox checked and merges hover classes" do
      form = to_form(%{"interest_tahoe" => "true"}, as: :volunteer)
      assigns = %{form: form}

      html =
        rendered_to_string(~H"""
        <.checkbox_card
          field={@form[:interest_tahoe]}
          icon="hero-home-modern"
          label="Tahoe"
          description="Support our mountain retreat at Lake Tahoe."
          hover_class="hover:border-orange-200"
          phx-debounce="blur"
        />
        """)

      assert html =~ ~r/<input[^>]*type="checkbox"[^>]*\bchecked\b/
      assert html =~ "hover:border-orange-200"
      assert html =~ ~s(phx-debounce="blur")
      assert html =~ "Tahoe"
    end
  end

  describe "last_edited_by/1" do
    test "formats the timestamp in Pacific time by default" do
      assigns = %{
        user: %{first_name: "Morgan", last_name: "Lee"},
        at: ~U[2024-03-15 05:00:00Z]
      }

      html =
        rendered_to_string(~H"""
        <.last_edited_by user={@user} at={@at} />
        """)

      assert html =~ "Last edited by"
      assert html =~ "Morgan Lee"
      assert html =~ "Mar 14, 2024 at 10:00pm"
      refute html =~ "Mar 15, 2024 at 5:00am"
    end

    test "accepts a custom formatter" do
      assigns = %{
        user: %{first_name: "Ada", last_name: "Lovelace"},
        at: ~U[2024-03-16 02:30:00Z],
        formatter: &YscWeb.Admin.DateTimeDisplay.format_utc_date/1
      }

      html =
        rendered_to_string(~H"""
        <.last_edited_by user={@user} at={@at} formatter={@formatter} />
        """)

      assert html =~ "Ada Lovelace"
      assert html =~ "Mar 15, 2024"
      refute html =~ "7:30pm"
    end

    test "renders nothing when user or timestamp is missing" do
      assigns = %{user: %{first_name: "Morgan"}, at: nil}

      html =
        rendered_to_string(~H"""
        <.last_edited_by user={@user} at={@at} />
        """)

      refute html =~ "Last edited by"

      assigns = %{user: nil, at: ~U[2024-03-15 05:00:00Z]}

      html =
        rendered_to_string(~H"""
        <.last_edited_by user={@user} at={@at} />
        """)

      refute html =~ "Last edited by"
    end
  end

  describe "membership_qr_modal/1" do
    test "renders check-in copy, details, and lifetime valid-until" do
      assigns = %{
        token: "membership-qr-token",
        details: %{
          type_label: "Lifetime Membership",
          member_since: ~D[2019-06-15],
          renewal_date: nil,
          is_sub_account: false,
          primary_name: nil
        }
      }

      html =
        rendered_to_string(~H"""
        <.membership_qr_modal
          id="membership-qr-modal"
          token={@token}
          details={@details}
          timezone="America/Los_Angeles"
          wallet_platform={:both}
        />
        """)

      assert html =~ ~s(id="membership-qr-modal")
      assert html =~ "My Membership QR"

      assert html =~
               "Show this at check-in so a volunteer can confirm your membership."

      refute html =~ "Show this to an admin for membership verification"
      assert html =~ "Type"
      assert html =~ "Lifetime Membership"
      assert html =~ "Member Since"
      assert html =~ "Jun 15, 2019"
      assert html =~ "Valid Until"
      assert html =~ "Forever ✦"
      assert html =~ "text-emerald-700"
      refute html =~ "Through"
      refute html =~ "Add to Apple Wallet"
      refute html =~ "Add to Google Wallet"
      assert html =~ "Close"
    end

    test "renders renewal date, through row, and wallet badges when enabled" do
      assigns = %{
        token: "membership-qr-token",
        details: %{
          type_label: "Family Membership",
          member_since: ~U[2021-01-01 08:00:00Z],
          renewal_date: ~U[2027-03-05 06:00:00Z],
          is_sub_account: true,
          primary_name: "Pat Primary"
        }
      }

      html =
        rendered_to_string(~H"""
        <.membership_qr_modal
          id="settings-membership-qr-modal"
          token={@token}
          details={@details}
          timezone="America/New_York"
          apple_wallet_enabled?={true}
          google_wallet_enabled?={true}
          wallet_platform={:both}
        />
        """)

      assert html =~ ~s(id="settings-membership-qr-modal")
      assert html =~ "Family Membership"
      assert html =~ "Mar 5, 2027"
      refute html =~ "Forever ✦"
      assert html =~ "Through"
      assert html =~ "Pat Primary"
      assert html =~ "Add to Apple Wallet"
      assert html =~ ~s(href="/wallet/membership")
      assert html =~ "Add to Google Wallet"
      assert html =~ ~s(href="/wallet/membership/google")
      refute html =~ "pay.google.com"
    end

    test "hides wallet badges when the detected platform does not match" do
      assigns = %{
        token: "membership-qr-token"
      }

      html =
        rendered_to_string(~H"""
        <.membership_qr_modal
          id="membership-qr-modal"
          token={@token}
          timezone="Etc/UTC"
          apple_wallet_enabled?={true}
          google_wallet_enabled?={true}
          wallet_platform={:google_only}
        />
        """)

      refute html =~ "Add to Apple Wallet"
      assert html =~ "Add to Google Wallet"
      assert html =~ ~s(href="/wallet/membership/google")
    end
  end
end
