# Site Archiving Toolkit installer

A [Virtuozzo Application Platform](https://www.virtuozzo.com/application-platform-docs/) (JPS) installer for the [Site Archiving Toolkit](https://github.com/TaylorJadin/site-archiving-toolkit).

It sets up a Docker Engine node, builds the toolkit from source, and starts its web server at the environment's address, behind the platform's load balancer (which handles HTTPS). Archives can be password-protected (username `archive`), which the installer offers by default.

On the node:

- `site-archiving-toolkit` (or `sat`) opens the app. Run `site-archiving-toolkit help` for its commands.
- Settings (`.env`) and crawls are in `/root/site-archiving-toolkit`.
- The aliases from the script version (`archive`, `attach`, `quit-crawlers`, `start-server`, `stop-server`) still work.

## Updating

The **Update Site Archiving Toolkit** add-on builds the latest version and updates Browsertrix Crawler. Crawls and settings are kept, and a crawl in progress keeps going.

Environments installed with the script version of the toolkit have the old update button, which can't update to this version. Instead, open Web SSH on the node and run:

```bash
curl -fsSL https://raw.githubusercontent.com/TaylorJadin/site-archiving-toolkit-jps/main/install.sh | bash -s -- --url https://YOUR-ENV-DOMAIN
```

This stops any crawl the script version is running, replaces the scripts with the app, and keeps your crawls and the Browsertrix settings from `archive.ini`. The web server is then public; set a password in the app's settings (press <kbd>s</kbd>) if you'd like one.

`install.sh --help` lists its options.
