# Trimtime team server

Shows a team which projects its time goes into. One small Docker container with one data volume. Macs send it one total per project and day; what is and isn't sent is described in the [main README](../README.md#team-sync).

| Port | What | Who should reach it |
| --- | --- | --- |
| 8092 | Sync, for the Macs | Your network or Tailscale only |
| 8093 | Dashboard and AI connector | Your network, or published with Tailscale Funnel |

The ports don't clash with SSD Pety (8090 and 8091), so both can run on one machine.

## Set up

1. Copy this `server` folder to the machine, for example as `trimtime`.
2. Copy `.env.example` to `.env` and fill in `TEAM_KEY` and `DASHBOARD_PASSCODE`.
3. In that folder, run:

   ```bash
   docker compose up -d --build
   ```

4. Open `http://<server>:8093` and enter the passcode.
5. On each Mac, open Trimtime's **Settings → Team sync → Join** and enter `<server>:8092`, the team key and a name.

Port 8092 is plain http. Away from the studio, reach it over [Tailscale](https://tailscale.com), which encrypts it. Don't open it to the internet.

A Mac syncs every 5 minutes, and keeps its time until the server can be reached.

## Publish the dashboard (optional)

This gives the dashboard and the AI connector an https address, `https://trimtime.<your-tailnet>.ts.net`, that works without Tailscale. Anyone with the link still needs the passcode. MagicDNS, HTTPS certificates and Funnel must be on in the Tailscale admin.

```bash
docker compose -f docker-compose.yml -f docker-compose.tailscale.yml up -d --build
```

The first time, open the sign-in link from `docker logs trimtime-ts`, then disable key expiry for `trimtime` in the admin's Machines list.

## Which videos count as one project

Videos from one shoot become one project by themselves, going by their names and dates: "F1 Thursday" and "F1 second" show as **F1**, with both videos and their time on its page.

- The names have to start the same way: a code like `F1`, two or more words like `Mina Cup` (also written `Minacup`), or one whole name inside another. Words like "Interview", "Birthday" or "Dubai" aren't enough.
- The work has to be within 30 days, or 7 days if the names share only one ordinary word. A later shoot for the same client becomes its own project, with its month added: **F1 (Dec 2026)**.
- It never undoes what people rename, merge or split.

So for a tidy dashboard, start every video's project name with the shoot: "Hotel Launch teaser", "Hotel Launch interviews".

This is done on the server by fixed rules. No names are sent to any AI service.

## Fixing it by hand

The same name on two Macs counts as one project; capitals, spaces, dashes and underscores don't matter. For anything else, open the project on the dashboard and use **Rename** or **Merge or split** in the ⋯ menu beside its title. Nothing is lost by merging: names can be split off again.

**Several at once:** click **Select** in the Projects list, tick some, then **Merge**, **Archive** or **Delete**. Every row also has a ⋯ menu.

**Archive** hides: archived projects leave every page, total and AI answer. Their time still arrives, and they can be restored from **Archived** at the bottom of the Projects page. A new video from an archived shoot starts a project of its own, so new work is never hidden.

**Delete** is for good: the time goes from the dashboard for everyone, and anyone with the passcode can do it. It asks twice, and you have to type `delete` (or `delete 3` for three projects). The Macs keep their own time, and sending it again doesn’t bring the project back. Work on a later day starts it again with only the new time.

**Are all Macs syncing?** The line at the foot of the dashboard says so. A Mac only counts as quiet after 3 days, so sleeping or being switched off over a weekend is fine.

Anyone with the passcode can do all of this.

## Connect an AI (optional)

Set `AI_KEY` in `.env` and start the server again. The connector is read-only and sees what the dashboard shows, never anyone's hours.

- **AI apps with connectors (MCP):** add `https://<dashboard address>/mcp/<AI_KEY>`, or `/mcp` with the header `Authorization: Bearer <AI_KEY>`. Cloud AIs such as Claude and ChatGPT need the published https address.
- **Anything else** can read JSON:

| Address | Gives |
| --- | --- |
| `/api/ai/summary?from=&to=&group_by=` | Hours by `project`, `day`, `week` or `month` |
| `/api/ai/projects?name_contains=` | Every project, its dates and who worked on it |
| `/api/ai/log?from=&to=&project=` | Hours per project and day |

Send the key as the same header, or add `key=<AI_KEY>`. Dates are `YYYY-MM-DD`; without them you get this week. An address with the key in it works like a password, so prefer the header where you can.

## Look after it

```bash
docker exec trimtime trimtime-server devices
```

lists the Macs. `revoke <id>` stops one from syncing, `allow <id>` lets it join again, and `remove <id>` deletes it with all the time it sent.

- **Backups:** the `backup` service copies the database when it starts and every night at 03:15, and keeps 14 days. Set `BACKUP_DIR` in `.env` to a folder on another disk, or one that leaves the machine. `docker logs trimtime-backup` shows how it went, and `docker exec trimtime-backup backup.sh once` makes one now. Keep a copy of `.env` yourself: it isn't in the backups, because it holds the keys.
- **Restore a backup:** in the server's folder, with the folder of the day you want:

  ```bash
  docker compose stop
  docker run --rm -v trimtime_data:/data alpine sh -c "rm -f /data/team.sqlite*"
  docker cp <BACKUP_DIR>/trimtime-2026-12-31/. trimtime:/data
  docker compose start
  ```

  The Macs notice that the server is behind and send all their days again. What people changed on the dashboard since the backup (names, merges, archived and deleted projects) has to be done again.
- **Move to another machine:** start the server there once with the same `.env`, then restore the newest backup as above. The Macs recognise the data by its instance ID, so after joining at the new address they carry on where they were.
- **Update:** replace the files, keep `.env`, and run the start command again. `docker compose down -v` deletes all the data, so leave out the `-v`.
- **Forgotten passcode:** change `DASHBOARD_PASSCODE` and start again. Everyone enters the new one.
- **Too many wrong passcodes:** ten from one address lock that address out for 15 minutes, and nobody else. On Docker Desktop, everyone who opens the dashboard on the local network counts as one address; the published https address tells visitors apart.

## Tests

```bash
docker run --rm -v "$PWD":/src -w /src golang:1.27-alpine go test ./...
```
