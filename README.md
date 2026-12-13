# Meet-A-Buddy

Static student study-buddy app using Supabase Auth, Postgres, and Storage.

## Authentication and routes

- `/` serves the sign-in and sign-up page.
- `/app.html` serves the app after the Vercel middleware validates its Supabase access token with the Auth `/user` endpoint.
- The browser keeps the Supabase session and mirrors its access token into a same-site cookie for the route check. No service-role key is used.
- Public database tables have row-level security enabled. Keep database access rules in Supabase RLS policies; the route gate only controls the app document.
- Email confirmation redirects to `https://meet-a-buddy.vercel.app`; add that URL to Supabase Auth's allowed redirect URLs if it is not already listed.

The Vercel project must deploy this directory as its project root. The app uses the existing Supabase project `wsepbcyzwwhhfmmsjsat`.

