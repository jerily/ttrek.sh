# Build a community website with ttrek

On Sunday morning the volunteers at Juniper Yard have thirty envelopes
of seeds to sort. They need a place to ask for help, a set of instructions
everyone can find and a way to tell people how it went.

In this guide you’ll use **Discussions** to recruit helpers, the
**Handbook** to share instructions and the **Journal** to write up the
morning. You’ll also try approving a post and editing the homepage.
Juniper Yard is a fictional neighbourhood garden and workshop. You can
adapt the example for your own group.

If you’re the only person writing, try the [personal site](/docs/websites/personal-site).

## 1. Start Juniper Yard

Follow [Getting started](/docs/getting-started) to install ttrek 2.2.0 or
later and the build tools. Open a terminal in your projects folder. Choose
a new or empty directory for the example.

```sh
ttrek clone example-community -outdir my-community
cd my-community
ttrek install -y
./main.tcl
```

The first install downloads packages and builds their dependencies.
The site uses SQLite on your computer. There’s no database server to set up.
Leave the terminal running. Open [localhost:8080](http://localhost:8080)
and choose **Plan a visit** to find the gate. Try **Handbook** to read
about the seed shelf, then **Journal** to see how the envelopes ended up
in a bakery cupboard.

![Juniper Yard’s homepage with the green gate, a link to join and the start of the weekly schedule](images/build-websites/community-home.png)

If you already have the personal site on port 8080, run
`./main.tcl --port 8081` and use [localhost:8081](http://localhost:8081)
throughout this guide. Stop the server with **Ctrl-C**. When you restart,
use the same directory and port.

## 2. Join as a member

1. On the homepage, choose **Join the yard**.
2. Enter `nell@example.test`, a first and last name, and a test password
   of at least 15 characters. Choose **Create account**.
3. Enter the six-digit verification code displayed on the local page.
   Verification signs you in. Your account menu takes the place of
   **Hello, sign in**.

The local preview shows its own codes so you can practice without a mail
service. Keep this preview on your computer. The site starts with no
accounts. Registering first gives you the same access as any other member.

Open a second, private browser window and keep it signed out. Use that
window to check what a visitor can read as you work.

## 3. Ask the neighbourhood for help

In the signed-in window, choose **Start a discussion**. Give the topic a
specific title such as **Who can help sort seeds on Sunday?**. Choose
**Markdown** in the editor and try this message.

```markdown
I’ll bring the **bean and pea packets** to the long table at ten.
We have about thirty envelopes to label.

Could someone bring two pencils and a spare biscuit tin?
[Here’s how we label the packets.](/wiki/seed-shelf)
```

You can use **Add files** to include a picture. Choose **Post**, then
refresh the homepage in the private window. **Around the table** lists
recent public discussions. Follow the new topic and check the handbook
link. A visitor can read the message and its attachments. Replying
requires a verified account.

## 4. Give your volunteers different jobs

Stop the server. Create a file called `site.ini` beside `main.tcl` and
save the following settings. This private file overrides the defaults in
`etc/config.ini`.

```ini
[groups]
admin = nell@example.test
editor = mira@example.test
moderator = rowan@example.test

[mount@forum]
moderation = true
```

Restart with the override file. Include `--port 8081` as well if you used
that port earlier.

```sh
./main.tcl --config site.ini
```

Refresh the signed-in window. Nell can now open `/admin`. If you need to
sign in again, use the account menu and choose a password or an email code.
You can try each role by registering its address in a separate browser
profile. Listing an address in the file grants that role when the person
verifies the address. It doesn’t create the account.

| Role | Try this |
| --- | --- |
| Member | Start a topic, reply and attach a file. |
| Editor | Update a handbook page or publish a journal entry. |
| Moderator | Approve a submission, hide a reply or lock a topic. |
| Administrator | Do all of the above, manage users and groups, and edit site labels. |

Use commas to list more than one email address in a group. Restart after
changing the file. The permissions for each group are in `main.tcl`.
Administrators can use **Manage users** and **Manage groups** in `/admin`.
Keep the administrator list in your private configuration.

## 5. Try moderation

Open Nell’s original discussion. As an administrator she can now see the
moderation controls.

![Nell’s discussion with a link to the seed instructions and controls for hiding, locking and viewing history](images/build-websites/community-discussion.png)

1. In a separate browser profile, register an ordinary member such as
   `sam@example.test`. Reply to Nell with “I can bring the tin.” Refresh
   the signed-out window. The reply is waiting for review.
2. As Nell or Rowan, open **Discussions**, then **Pending moderation**
   at `/forum/moderation`. Find the reply, review it and approve it with
   a short reason. Refresh the visitor window to see the reply.
3. Try **Lock** on the topic once the volunteers have what they need.
   Visitors can still read it. **Unlock** reopens replies.
4. Try **Hide** and check the visitor window again. Hiding a topic also
   hides its attachments from visitors. Restore the topic, then open
   **Moderation history** to see who took each action and why.

For immediate publication, change `moderation` to `false`. To add an
image challenge when posting, set `posting_captcha = true` in the same
`[mount@forum]` section. Restart with `--config site.ini` each time.

## 6. Edit the handbook and publish a story

As Nell or Mira, go to `/wiki/_edit/home`. Add “Meet at the long table
at ten this Sunday.” to the introduction and save. Refresh the homepage
in the signed-out window. The new paragraph appears immediately.

![The handbook editor showing the homepage introduction, formatting tools, Markdown switch and attachments](images/build-websites/community-editor.png)

The weekly timetable works the same way. Edit `/wiki/_edit/weekly-round`
to change the time or location. To write a separate guide, open
`/wiki/_new`. If someone else saves a revision while you’re writing,
copy your changes, reload the page and merge your work with theirs.

After the event, visit `/blog/_new`. Give the journal entry a title,
choose a date and write a short report. Try this in Markdown mode.

```markdown
We finished all thirty envelopes by eleven. The spare tin now holds
the packets that still need a date. Thanks to Sam for bringing it.

Next Sunday we’ll [restock the seed shelf](/wiki/seed-shelf).
```

Publish the entry and check **Letters from the yard** on the homepage.
It lists the three most recent entries.

The handbook, journal and discussions each have a separate file library.
A file in your library stays private until attached to public content.
Use the signed-out window to check exactly what you’re sharing.

## 7. Make the site your own

Change the name and navigation in `templates/layout-yard.jinja`, the title
in `main.tcl` and the place name in `templates/home.jinja` and
`library/home.tcl`. Replace the picture in `public/yard.svg` and adjust
the colours in `public/style.css`. If you change a public filename, update
its entry in `app.json` and its references in the templates.

| What to customize | Where to start |
| --- | --- |
| Welcome and timetable | `content/wiki/home.md` and `content/wiki/weekly-round.md` |
| The **Plan a visit** page | `content/wiki/first-visit.md` |
| Journal entries | `content/blog/YYYY-MM-DD-slug.md` |
| English and Canadian French labels | `i18n/yard.json` |
| Language preference | `etc/prefs.json` and the footer in `templates/layout-yard.jinja` |
| Homepage sections | `library/home.tcl` and `templates/home.jinja` |
| Package routes and settings | `app.json` |
| File libraries and publishing rules | `site.tcl` |

Choose **Français** in the footer. **Handbook** becomes **Guide pratique**.
The preference changes translated interface labels. Your stories stay in
the language you wrote them in.

The executable `main.tcl` starts `ttrek-web-host` using the project’s Tcl 9.1.
It begins with this line.

```tcl
#!/usr/bin/env -S ttrek run -- tclsh9.1
```

The named command `ttrek run -script start` runs the same file.
`app.json` assigns a URL prefix to each service. For example,
`ttrek-web-forum` handles `/forum`, while a separate `ttrek-web-files`
mount handles `/forum/files`. Keep each file mount before its parent
so the more specific path is matched first.

## 8. Keep the community’s work

The server imports Markdown when it starts. Editing in the browser adds a
database revision and leaves the source file alone. An unchanged file
preserves the browser revision on restart. A changed source publishes
another revision. Removing an imported source deactivates its page.
Check for browser edits before replacing a file.

Back up your project files and private configuration. Stop the server and copy
the whole `data/example-community/` directory. It contains `yard.sqlite3`,
the account keys in `accounts.keys` and local uploads under `s3_files/`.
Keep this backup private. A fresh clone alone can’t recover members,
discussions, uploads or posts created in the browser.

## If something gets stuck

| What you see | What to try |
| --- | --- |
| The server cannot bind its port | Choose another port and use it in the browser too. |
| A code is rejected | Use the latest code in the browser session that requested it. |
| A role is missing | Check the verified address and restart with the correct `--config` file. |
| A post is missing | Check **Pending moderation** for topics and replies. |
| Your work seems to have disappeared | Check the working directory, database and `data_directory` before making changes. |
