-- NULL preserves the day-start convention of all existing accounts, including
-- opening journals whose time was only a side effect of the date picker.
ALTER TABLE accounts ADD COLUMN opening_through INTEGER
    CHECK (opening_through IS NULL OR (known_from IS NOT NULL AND opening_through BETWEEN -62135596800 AND 253402300799));

-- The original timestamp determines which side of the cutoff a reversal belongs
-- to. The opening posting itself is the starting balance and always counts.
DROP VIEW v_account_balances;
CREATE VIEW v_account_balances AS
SELECT a.id AS account_id, a.kind, a.is_spendable,
       CASE
           WHEN a.known_from IS NULL AND a.kind NOT IN ('income','expense','equity','suspense') THEN NULL
           WHEN a.kind IN ('credit_card','pay_later','personal_payable','consumer_loan','income','equity')
                THEN -COALESCE(sum(p.amount_minor),0)
           ELSE COALESCE(sum(p.amount_minor),0)
       END AS balance_minor
FROM accounts a LEFT JOIN v_posted_lines p ON p.account_id = a.id
    AND (a.known_from IS NULL OR a.kind IN ('income','expense','equity','suspense')
         OR p.business_day > a.known_from
         OR (p.business_day = a.known_from AND (
             a.opening_through IS NULL OR p.transaction_kind = 'opening'
             OR CASE WHEN p.reverses_id IS NULL THEN p.occurred_at ELSE
                 (SELECT t.occurred_at FROM postings original JOIN transactions t ON t.id=original.transaction_id
                  WHERE original.id=p.reverses_id) END > a.opening_through)))
GROUP BY a.id;

PRAGMA user_version = 9;
