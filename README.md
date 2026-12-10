# Shortline

Every line in Toronto, before you leave home. Built at Supabase Builder Day Toronto, 10 December 2026.

Live wait times for walk-in places (barbers, clinics, food trucks, repair shops) on one map. Pick the shortest line, take a ticket from your phone, and get buzzed when it's your turn. No app, no sign-up.

## How it uses Supabase
- **Database:** places, anonymous tickets and a `place_waits` view that works out each place's live wait.
- **Realtime:** the map, the customer's ticket and the front desk all update the moment anyone joins or is called.
- **Row Level Security + functions:** the browser holds only the public anon key. It can read places and anonymous tickets, and change things only through `create_place`, `join_queue`, `join_queue_with_phone`, `leave_queue`, `call_next`, `desk_tickets` (which needs the place's owner key) and `demo_tick`. Owner keys and phone numbers sit in tables the public can't read.

## Pages
- `/` map of live waits, sorted by shortest wait or distance
- `/list.html` a business lists itself: name, category, spot on the map, average minutes. It gets a private front-desk link.
- `/join.html?p=<id>` take a ticket (optional phone number, only the front desk can see it), see your place in line, get buzzed
- `/owner.html?p=<id>&key=<owner key>` front desk: Call next, plus a QR code for the door

Static files only, so any static host works. Set the project URL and anon key in `config.js`, and apply `supabase/migrations/` to the project.

Apart from Fade Street Barbers, the places in the seed data are made up, and their lines move by themselves (`demo_tick`) so the map shows what a busy city looks like.
