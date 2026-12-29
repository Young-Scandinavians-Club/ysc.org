# Sharing news posts and events to Facebook and Instagram

The post and event editors can share to the club's existing Facebook page and Instagram account. It talks to Meta's Graph API directly; there is no service in between.

## What admins see

Only admins can share. Volunteers publish as before, without the dialog. The `post_share` and `event_share` permissions in `YscWeb.Authorization.Policy` decide this.

Clicking **Publish** opens a dialog with a checkbox and an editable caption for each network. Both are off by default. A published post or event can be shared later, or a failed share repeated, from **⋮ → Share to social media**.

- **Facebook** gets a link post. Facebook builds the card from the page's Open Graph tags.
- **Instagram** gets the featured image, or the event's cover image. It is converted to JPEG, and padded with white when its shape is outside the 4:5 to 1.91:1 range Instagram accepts.

Editing, deleting or cancelling the original does not change what was shared.

### Events

An event is shared as an ordinary post, never as a Facebook event, because sign-ups happen on the website. The suggested caption has the title, date, place and summary. On Facebook it ends with a link to the event page. Links don't work in Instagram captions, so there it points to the list of events, whose address is short enough to type.

Events that are over can't be shared. A scheduled event is not shared when it goes live; an admin shares it from the menu afterwards.

## Configuration

| Variable | Value |
| --- | --- |
| `META_ACCESS_TOKEN` | System user token for the club's Meta app |
| `META_PAGE_ID` | Id of the Facebook page |

Sharing is hidden unless both are set. Set them as secrets on the production app only: there is no test mode, so any environment that has them posts to the real accounts.

### Creating the token

1. The Instagram account must be a Business or Creator account linked to the Facebook page, and both must be in a Meta business portfolio.
2. Create an app at <https://developers.facebook.com/apps/creation/> connected to that portfolio, with the use cases for managing a Page and managing Instagram content.
3. In the portfolio's settings, add a system user and assign it the page, the Instagram account and the app.
4. Generate a token for that user and app that never expires, with `pages_show_list`, `pages_read_engagement`, `pages_manage_posts`, `instagram_basic`, `instagram_content_publish` and `business_management`.

Meta does not require [App Review](https://developers.facebook.com/documentation/instagram-platform/app-review) for an app that only manages its owner's accounts. Posts made while an app is in development mode [may only be visible to people with a role on the app](https://developers.facebook.com/documentation/development/build-and-test/app-modes), so check a real post while logged out before relying on this.

## How it works

`Ysc.Social.share/3` stores one `social_shares` row per network and queues `YscWeb.Workers.SocialShareWorker`. A row belongs to either a post or an event. Unique indexes on each with the platform keep anything from being shared twice.

Meta has no idempotency key, so repeating a publish request can post twice. The worker retries everything before that request. If the request itself gets no clear answer, the share becomes `unknown` and the editor asks a person to check the account first.

## When sharing fails

The dialog shows the reason, and the failure is reported to Sentry. If it says access needs to be renewed, generate a new token as above and replace `META_ACCESS_TOKEN`.

Meta supports each API version for about two years. The version is set in `Ysc.Social.MetaClient`; check [the changelog](https://developers.facebook.com/docs/graph-api/changelog) before raising it.
