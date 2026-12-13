# Working on Kura

Keep this repository focused on the Elixir backend. The Flutter reader consumes its API.

- Use Phoenix for HTTP endpoints and Ash for domain actions and authorization.
- Verify purchases with WooCommerce before granting access to paid content. Never trust a purchase claim from the Flutter client alone.
- Check reader access before serving private files from Cloudflare R2. Keep provider credentials on the server and out of Git.
- Update the README with setup and test commands when the application exists.
