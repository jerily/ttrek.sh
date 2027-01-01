# Your first personal website with ttrek

Alex Rivers walks a mile of canal towpath with a pocket recorder. On one
walk a train drowns out the water. On the next, the recorder catches a
bicycle crossing the bridge. Alex keeps the stories in a **Journal** and
the useful bits, including a small Tcl program, in a **Notebook**.

In this guide you’ll take over Alex’s fictional site, write a page of your
own, and link to it from your first journal entry. You need a text editor,
a terminal and a browser. Visitors can read the site without signing in.
For a site where other people can write too, see
[Build a community website](/docs/websites/community).

## 1. Get the example and start it

Follow [Getting started](/docs/getting-started) to install ttrek 2.2.0 or
later and the build tools. Open a terminal in your projects folder and run

```sh
ttrek clone example-personal-site -outdir my-personal-site
cd my-personal-site
ttrek install -y
./main.tcl
```

Choose a new or empty folder for `-outdir`. The first installation takes a
while because ttrek downloads and builds dependencies in `ttrek-venv/`.
Leave the server running and open [localhost:8080](http://localhost:8080).

![Alex Rivers’ homepage with an illustrated field note, journal and notebook navigation](images/build-websites/personal-home.png)

Select **Try the recording log**. The example counts visits to each place
along the canal. You can try it in a second terminal from the same directory.
Run `ttrek run -- tclsh9.1`, paste the program from the page, then enter
`exit`. You should see `Railway bridge` and `Lock Four` once each.

![A notebook page with the Tcl recording log and an explanation of its output](images/build-websites/personal-page.png)

Stop the server with **Ctrl-C**. After you edit a file, run `./main.tcl`
again and refresh the browser. You only need to install again when the
dependencies change. If port 8080 is busy, use `./main.tcl --port 8090`
and open [localhost:8090](http://localhost:8090).

## 2. Put your name on the site

Open `templates/layout-base.jinja`. Replace Alex’s name, initials, byline,
page description and footer. Check the source link in the footer too.
This layout surrounds the homepage, notebook pages and journal entries.

Open `templates/home.jinja`. Rewrite the introduction and the note headed
**On the workbench**. Leave the two `widget` calls in place. They fill in the
journal and notebook lists from your writing.

For example, suppose you’re learning to draw the buildings on your street.
Try this introduction in place of Alex’s paragraph.

```html
<p class="intro-description">
  I’m Jo. Every Sunday I draw one shopfront on Brook Street.
  Here you can see the sketches and borrow my drawing exercises.
</p>
```

Change the title in `main.tcl` and update `content/wiki/about.md` and
`content/wiki/now.md`. Restart and follow **About** and **Now** to see how
the same navigation works on each page.

## 3. Add a notebook page

Use the notebook for material you’ll keep updating. Create
`content/wiki/shopfronts.md` and save the following Markdown.

```markdown
# A five-minute shopfront sketch

1. Draw a rectangle for the whole building.
2. Mark the top of the door and carry that line across the windows.
3. Spend the last minute on one detail you would miss from a car.

My favourite so far is the little brass bell above the bakery door.
```

Restart and open **Notebook**. The first heading supplies the title. The
filename gives the page its address, `/wiki/shopfronts`. Change the title
and the address stays the same. The new page also appears in the notebook
list on the homepage.

In `templates/home.jinja`, replace the link to the recording log with
`<a href="/wiki/shopfronts">Try a five-minute sketch →</a>`.

## 4. Write a journal entry

Use the journal to tell the story behind a notebook page. Create
`content/blog/2026-11-15-bakery.md` with this text.

```markdown
# The bakery before breakfast

The baker switched on the lights halfway through my drawing.
Suddenly I could see trays of rolls where I’d drawn the reflection
of a tree. I kept the tree.

Here’s the [five-minute exercise](/wiki/shopfronts) I used.
```

Restart and open **Journal**. Follow the link in your new entry to the
notebook. Then go home and check **Recent entries**. It shows the three
newest posts. The complete journal keeps the fourth one.

Use a real date and a short name in the form `YYYY-MM-DD-slug.md`.
The address for this entry is `/blog/2026-11-15-bakery`. The date controls
ordering. Even future-dated files go live at startup, so keep drafts outside
`content/blog/`.

## 5. Show a sketch

Put your picture in `public/bakery.jpg`. In `app.json`, update the existing
`cdn` section so the host can serve it.

```json
{
  "cdn": {
    "files": ["public/style.css", "public/notebook.svg", "public/bakery.jpg"]
  }
}
```

Add this line to the journal entry, then restart and refresh the page.

```markdown
![Pencil sketch of a bakery with a tree reflected in the window](/bakery.jpg)
```

The leading slash makes the link work from any page. The browser requests
`/bakery.jpg` even though the file lives under `public/`. Use the same
approach for another picture. Keep anything private out of the public list.

## 6. Know what to keep

Your Markdown, templates, styles, illustrations and application files are
the source of the site. Keep them together in version control. The server
builds a local SQLite database under `data/example-personal-site/` and
synchronizes the Markdown at startup. Removing a file removes its page on
the next start. Update any links to it as well.

| To change | Open |
| --- | --- |
| Fonts, colours and layout on small screens | `public/style.css` |
| The homepage illustration and tab icon | `public/notebook.svg` |
| The number of recent entries | `library/home.tcl` |
| The homepage route and public files | `app.json` |
| The read-only notebook and journal | `site.tcl` |
| Package versions and the start command | `ttrek.json` |

`main.tcl` starts `ttrek-web-host`. Its first line tells the operating system
to run Tcl 9.1 in the project environment.

```tcl
#!/usr/bin/env -S ttrek run -- tclsh9.1
```

The named command `ttrek run -script start` runs the same file.
`site.tcl` mounts `ttrek-web-wiki` and `ttrek-web-blog` for reading.
`library/home.tcl` collects their widgets for the homepage. There’s no
account setup or browser editor.

## If something gets stuck

| What you see | What to try |
| --- | --- |
| A build tool is missing | Install the named tool and repeat `ttrek install -y`. |
| The browser cannot connect | Keep the terminal open and use the same port as the server. |
| A page still shows old text | Check the filename, save it, stop the server, start it from the project directory and refresh. |
| A picture is missing | Check the exact spelling and case in `public/`, `cdn.files` and the Markdown link. Open the picture’s URL directly. |
| A journal post is missing from the homepage | Look in **Journal** and check the date in the filename. |
