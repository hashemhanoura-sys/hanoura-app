# Run on a STAGING Supabase project first (never on live data)
1. Create a fresh project, run the 6 base SQL files, then fc_schema_v2.sql. Expect "Success"; send me any error text.
2. Create two kitchens with two chefs (A and B). In the SQL editor impersonate a user:
   set local role authenticated; set local request.jwt.claims = '{"sub":"<USER-UUID>"}';
3. Acceptance checks to execute (I have NOT run these against a database):
   - TEST 8: purchase 10 kg @ RM100 then 10 kg @ RM140 -> fc_items.avg_cost = 0.012 per g.
   - TEST 9: call fc_post_production twice with the same request id -> second call returns 0 rows, on_hand deducted once.
   - TEST 10/11: stocktake with fc_post_count, then fc_actual_vs_theoretical.
   - TEST 12: as chef B select * from fc_items -> zero rows from kitchen A; calling A's functions raises 'not allowed'.
   - TEST 14: fc_post_waste twice with the same request id -> one movement.
   - TEST 15: fc_close_period, then insert a purchase dated inside the period -> 'financial period is closed'.
