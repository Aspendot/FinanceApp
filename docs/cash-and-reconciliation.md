# Where the money is

A paid bill used to lower only the payday forecast. The cash tile stayed high and the timeline showed another withdrawal under a paid badge. A successful refresh could also mean an old bank balance, and the web dashboard independently summed the schedule. These were different answers to the same question.

## Design

Keep three kinds of evidence separate.

1. A statement gives a dated balance per account. Coverage of the spending ledger is a separate boundary. Keep the statement immutable and replay only later movements, including genuinely new rows on the boundary day.
2. A payment notice or phone entry is provisional. A debit affects estimated cash once. A deferred card renewal affects its card, then its monthly bill moves bank cash. A receipt supplies detail. An unmatched transfer can be recorded from the phone while waiting for a bank feed. No action here moves money.
3. A scheduled bill is a reservation. Marking it paid turns the reservation into a current debit immediately. A matching notice or bank row replaces that estimate. Undo removes the local evidence. A paid row never has a future running balance.

A balance checked in the bank app is an observation for one account at a specific time in Japan. It leaves spending, categories and the statement untouched. Replay later evidence from that point. Show uncertainty where a bank supplies only a date. Let the user replace or remove the observation. Once a complete statement covers it, prefer the statement.

## One calculation

The phone and the private command line replay the same FinanceCore projection. The inputs are a versioned bundle, mapped bank transactions, authenticated notices, local edits and a Japan calendar day. Bank identity and notice matching happen before the schedule and cash math. Keep existing sender checks, parsers, categorization, encrypted transport and manual history. A second storage engine would add another migration without supplying fresher bank information.

Cash now is the account estimates less any unassigned phone payments. Cash left is cash now plus expected eligible inflows less open bills before payday. Show uncertain income and optional credit separately. Keep overdue obligations visible. Every surface uses the same settled timeline. A feed check time describes a refresh attempt. Only a statement date describes coverage.

## Boundaries

The PC owns the durable statement history and schedule. The phone owns local edits and can operate offline. The two encrypted files have separate writers. Replaying either file must be safe. New fields are optional on read. Keep the existing bundle format and preserve old checkoff keys. A failed projection must leave the last good export available. No raw inputs or private output belong in this repository.

Run the package tests and replay synthetic and private inputs separately. The Apple targets still require a signed-device check for lock behavior, background refresh and widget sharing, and a macOS build for SwiftUI and App Intents.

## Daily use

- Tap Cash now to trace the statement, checked balance, later debits and credits, pending notices and phone entries per account. An unknown posting time after a reading gets a review flag. Check the bank again to resolve it.
- Mark paid records the actual amount and account, even before the scheduled day. An existing merchant rule follows this payment. A unique amount and a meaningful title match can help with a manual bill. Inferred matches remain estimates. Undo is available for local entries.
- Record transfer captures one side of a transfer already made. A unique bank row with a matching date, direction, amount and description can replace it. Equal amounts alone leave a visible provisional entry. A new balance check or the closing statement supersedes it. Use a bill payment for a bill. Recording both would subtract it twice.
- Coming up folds past settled days. Open obligations, payment notices and local entries remain accessible. The forecast, cash questions, widgets and reminders use the settled schedule. A missing future cycle can roll forward as an estimate.
- Search accepts multiple terms, dates and yen comparisons. Filter refunds, confirmed payments and pending entries separately. Repeated charges in the last three complete months suggest possible renewals for review. A cap warning uses the current pace after at least a quarter of the month. Neither feature edits the plan automatically.

## Delivery and privacy

Privacy Mode hides free text, signed amounts, spending charts and interactive editors. Turn it off deliberately to open a sensitive detail or entry form. The phone keeps the same setting for new notifications and widget snapshots. The system controls when previously rendered widgets refresh.

The transfer shortcut opens a form for review. The payday shortcut requires authentication and checks Privacy Mode again after loading. The widget stores a reduced snapshot while masked. Masked bill reminders omit the title and amount. A missed advance reminder can fall back to the due date. Reminder scheduling leaves space for other notifications.

A refresh starts before the oldest applicable ledger or balance cutoff. An incomplete fetch upserts its rows. Missing accounts keep their uncovered rows for review. Reject replacement bundles that drop accounts, lose the payday schedule or regress statement coverage. Billing aliases travel in the encrypted subscription data. The local command `finance-feed replay` reads one private JSON object on standard input and returns an account breakdown and schedule on standard output. It checks the running balance against the payday total. The caller must keep both streams private.

The same inputs produce the same projection. Different devices can still have different cached evidence. Without a posted transaction, an alert or a user entry, an external transfer is invisible. Neither a successful refresh nor an estimate guarantees the bank's current balance.
