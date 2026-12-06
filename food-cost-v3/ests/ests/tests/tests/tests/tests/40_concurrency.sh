#!/usr/bin/env bash
# Concurrency tests: each case runs two psql sessions at once. The first session holds its
# transaction open with pg_sleep so the second one really contends for the same locks.
# NOT YET EXECUTED on PostgreSQL. Requires PGURL (superuser URL of the staging DB).
set -u
: "${PGURL:?set PGURL, e.g. postgresql://postgres@localhost:5432/fc3_test}"
KA=aaaaaaaa-0000-0000-0000-00000000000a
CHEF=c1000000-0000-0000-0000-00000000000a
q()  { psql "$PGURL" -qtA -c "$1"; }
ctx(){ q "select v from test.ctx where k='$1'"; }
rec(){ q "insert into test.results(name,ok,detail) values ('$1', $2, '$3')" >/dev/null; }
login="select test.login('$CHEF');"
# two sessions: A (holds ${3}s) then B (starts 0.7s later). Sets RC_A / RC_B.
race() {
  psql "$PGURL" -v ON_ERROR_STOP=1 -qtA -c "$login $1 select pg_sleep($3);" >/tmp/fc3_a.out 2>/tmp/fc3_a.err & pa=$!
  sleep 0.7
  psql "$PGURL" -v ON_ERROR_STOP=1 -qtA -c "$login $2" >/tmp/fc3_b.out 2>/tmp/fc3_b.err & pb=$!
  wait $pa; RC_A=$?; wait $pb; RC_B=$?
}

# C1: two receipts of 60 against a purchase line of 100 -> exactly one may succeed
L=$(ctx c1_line); R1=$(ctx c1_r1); R2=$(ctx c1_r2)
race "select public.fc3_add_receipt_line('$KA','$R1','$L',60);" "select public.fc3_add_receipt_line('$KA','$R2','$L',60);" 3
TOT=$(q "select coalesce(sum(received_qty_base),0) from public.fc3_receipt_lines where purchase_line_id='$L'")
rec "CONC two concurrent receipts cannot exceed ordered qty" "(($RC_A=0 and $RC_B<>0) or ($RC_A<>0 and $RC_B=0)) and $TOT = 60" "rcA=$RC_A rcB=$RC_B total=$TOT"

# C2: two approvals of 6 against stock 10 -> exactly one succeeds, stock ends at 4
W1=$(ctx c2_w1); W2=$(ctx c2_w2); I=$(ctx c2_item)
race "select public.fc3_decide_waste('$KA',gen_random_uuid(),'$W1',true);" "select public.fc3_decide_waste('$KA',gen_random_uuid(),'$W2',true);" 3
OH=$(q "select on_hand from public.fc3_item_balances where item_id='$I'")
rec "CONC two concurrent deductions cannot overdraw stock" "$OH = 4 and (($RC_A=0 and $RC_B<>0) or ($RC_A<>0 and $RC_B=0))" "rcA=$RC_A rcB=$RC_B on_hand=$OH"

# C3: stock count racing a purchase receipt on the same item/date -> ledger must stay consistent
I=$(ctx c3_item); RC3=$(ctx c3_receipt)
race "select public.fc3_post_receipt('$KA',gen_random_uuid(),'$RC3');" "select public.fc3_post_stock_count('$KA',gen_random_uuid(),'$I','2025-08-05',100,'loss');" 3
LEDGER=$(q "select coalesce(sum(qty_base),0) from public.fc3_movements where item_id='$I'")
OH=$(q "select on_hand from public.fc3_item_balances where item_id='$I'")
LASTV=$(q "select qty_after from public.fc3_movement_valuations where item_id='$I' order by seq desc limit 1")
rec "CONC stock count vs purchase keeps balance = ledger = last valuation" "$LEDGER = $OH and $OH = $LASTV and $OH >= 0" "rcA=$RC_A rcB=$RC_B ledger=$LEDGER on_hand=$OH"

# C4: period close racing an in-flight write -> closing balance must include the write
I=$(ctx c4_item); W=$(ctx c4_w)
race "select public.fc3_decide_waste('$KA',gen_random_uuid(),'$W',true);" "select public.fc3_close_period('$KA',gen_random_uuid(),'2025-02-01','2025-07-31','conc');" 3
CQ=$(q "select closing_qty from public.fc3_period_balances b join public.fc3_periods p on p.id=b.period_id where b.item_id='$I' and p.period_end='2025-07-31'")
rec "CONC period close waits for in-flight write and includes it" "$RC_A=0 and $RC_B=0 and '$CQ' = '7.0000000000'" "rcA=$RC_A rcB=$RC_B closing_qty=$CQ"
psql "$PGURL" -v ON_ERROR_STOP=0 -qtA -c "$login select public.fc3_submit_waste('$KA',gen_random_uuid(),'$I','2025-07-25',1,'other');" >/dev/null 2>/tmp/fc3_c.err
rec "CONC write into the closed period is rejected" "$(grep -c 'closed period' /tmp/fc3_c.err) = 1" "$(tr -d "'" </tmp/fc3_c.err | head -1)"

# C5: receipts touching the same items in opposite order post concurrently without deadlock
R1=$(ctx c5_r1); R2=$(ctx c5_r2)
psql "$PGURL" -v ON_ERROR_STOP=1 -qtA -c "$login select public.fc3_post_receipt('$KA',gen_random_uuid(),'$R1');" >/dev/null 2>/tmp/fc3_a.err & pa=$!
psql "$PGURL" -v ON_ERROR_STOP=1 -qtA -c "$login select public.fc3_post_receipt('$KA',gen_random_uuid(),'$R2');" >/dev/null 2>/tmp/fc3_b.err & pb=$!
wait $pa; RC_A=$?; wait $pb; RC_B=$?
DL=$(cat /tmp/fc3_a.err /tmp/fc3_b.err | grep -ci deadlock)
rec "CONC opposite-order receipts post without deadlock" "$RC_A=0 and $RC_B=0 and $DL=0" "rcA=$RC_A rcB=$RC_B deadlocks=$DL"
