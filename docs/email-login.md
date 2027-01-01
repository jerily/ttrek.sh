# Email-code sign-in

The site defaults to password sign-in. Include `email-login` in
`account.enabled_flows` to offer a one-time email code. Existing active
accounts keep their password and profile. New visitors create a verified
account when they confirm the code. With `account.login_after_email_verification`
enabled, registration resumes the requested page after verification.

Production queues all account emails, including new-account codes, in the same
SQS queue. The existing email worker sends them through SES and handles retries
and expired codes. Delivery requires
`account.email_enabled=true`. The LOCAL configuration example displays the
development code and uses mock SQS, Lambda and SES for the same queued delivery path.

Run `site.setup` after upgrading the account package. New accounts
have no profile row until names are saved; the existing `NOT NULL` name columns
remain valid. For installations older than 0.6.1, run `task_initdb_website` to add
the account activity column. “Manage users” then shows linked providers and
the last completed email-code sign-in. Existing accounts start with no recorded
email-code usage.

The proxy manifest and generated API Gateway template include GET, HEAD and
POST for `/user/email-login` and `/user/email-login/verify`.

`npm run build` includes `public/css/accounts.css` in `site.css` and creates a
standalone fingerprinted `accounts.<hash>.css`. Both are in the asset manifest
and browser-asset upload inventory used by `devops/upload-browser-assets.tcl`
during deployment. The shared page loads `site.css` from its configured CDN
URL. Publish the assets with the application release so the layout is available.
