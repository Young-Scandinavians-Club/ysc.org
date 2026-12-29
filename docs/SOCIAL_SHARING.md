# Sharing news posts to Facebook and Instagram

The post editor can share a news post to the club's existing Facebook page and Instagram account. It talks to Meta's Graph API directly; there is no service in between.

## What admins see

Only admins can share. Volunteers publish as before, without the dialog. The `post_share` permission in `YscWeb.Authorization.Policy` decides this.

Clicking **Publish** opens a dialog with a checkbox and an editable caption for each network. Both are off by default. A published post can be shared later, or a failed share repeated, from **⋮ → Share to social media**.

- **Facebook** gets a link post. Facebook builds the card from the post page's Open Graph tags.
- **Instagram** gets the featured image. It is converted to JPEG, and padded with white when its shape is outside the 4:5 to 1.91:1 range Instagram accepts.

Editing or deleting the website post does not change what was shared.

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

`Ysc.Social.share_post/3` stores one `social_shares` row per network and queues `YscWeb.Workers.SocialShareWorker`. The unique index on post and platform keeps a post from being shared twice.

Meta has no idempotency key, so repeating a publish request can post twice. The worker retries everything before that request. If the request itself gets no clear answer, the share becomes `unknown` and the editor asks a person to check the account first.

## When sharing fails

The dialog shows the reason, and the failure is reported to Sentry. If it says access needs to be renewed, generate a new token as above and replace `META_ACCESS_TOKEN`.

Meta supports each API version for about two years. The version is set in `Ysc.Social.MetaClient`; check [the changelog](https://developers.facebook.com/docs/graph-api/changelog) before raising it.
