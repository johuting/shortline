-- Only the nightly job and the database's own functions may run the reset
revoke execute on function expire_old_tickets(bigint) from anon, authenticated, public;
