# Source-to-target mapping

Where every column of the old workbook `crescent_tails_legacy.xlsx` goes in the new `petcare` database,
and what the migration does to it on the way. The same rules live in the code
(`sql/04_cleaning_functions.sql`, `sql/05_migration_procedures.sql`) and in six mapping tables
(`map_*` in `sql/02_staging_and_mapping.sql`), so a new spelling is a new row, not a code change.

Every sheet is first copied as plain text into a `stg_*` table with its sheet row number (`source_row`),
so any value in the database can be traced back to the cell it came from.

## Clients sheet -> `client`, `client_phone`

| Source column | Target | Rule |
|---|---|---|
| Client Name | `client.first_name`, `client.last_name` | "Last, First" or "First Last"; all-caps or all-lowercase names re-cased (`fn_proper`) |
| Phone | `client.phone`, `client_phone.phone` | digits only, 10 digits, leading 1 dropped (`fn_phone`); the key used to find the client from other sheets |
| Email | `client.email` | trimmed, lowercased, must look like an e-mail (`fn_email`); otherwise stored blank and flagged `C_BAD_EMAIL` |
| Address | `client.street` | trimmed |
| City, State, Zip | `client.city`, `state`, `zip` | State defaults to LA; ZIP+4 cut to 5 digits |
| Date Added | `client.client_since` | 4 date formats and Excel serial numbers (`fn_parse_date`); for merged duplicates the earliest date |
| Notes | not migrated | free text |

Row rules: blank row -> `C_BLANK`; name starting with "test" -> `C_TEST`; no usable phone -> `C_NO_CONTACT`; no name -> `C_NO_NAME` (all **rejected**).
Same phone as another row -> `C_DUP_PHONE`; same valid e-mail with a different phone -> `C_DUP_EMAIL` (both **merged**).
The kept row is the newest by Date Added; the newest valid e-mail wins; every old phone number stays in
`client_phone` (`is_current = 0`) so bookings typed with an old number still find the client.

## Pets sheet -> `pet`, `pet_vaccination`

| Source column | Target | Rule |
|---|---|---|
| Owner Phone | `pet.client_id` | looked up through `client_phone` (old numbers work); not found -> `P_NO_OWNER` rejected |
| Pet Name | `pet.name` | trimmed and re-cased; unique per client |
| Type | `pet.species` | `map_species` (dog, canine, k9, pup, cat, feline, kitty); anything else -> `P_BAD_SPECIES` rejected |
| Breed | `pet.breed` | trimmed |
| Birthday | `pet.birth_date`, `birth_date_is_estimate` | full date; "Mar 2019" -> 2019-03-01 with the estimate flag (`P_APPROX_BIRTH`); not a date -> blank, `P_BAD_DATE` |
| Weight | `pet.weight_lb` | "45", "45 lb", "45lbs", "20 kg" (x 2.20462, `P_KG_CONVERTED`); not understood -> blank, `P_BAD_WEIGHT` |
| Sex | `pet.sex` | M or F; anything else stored blank |
| Fixed? | `pet.is_fixed` | `map_yes_no` (y, yes, spayed, neutered / n, no) |
| Rabies Exp, Distemper Exp, Bordetella Exp | `pet_vaccination` (one row per vaccine) | date or blank; "n/a" means no record; anything else -> `P_BAD_VAX_DATE` |

Same client and same pet name (any case) -> `P_DUP` **merged**: the first row is kept and blank fields are filled from the copy.

## Sitters sheet -> `staff`, Price List sheet -> `service`

| Source | Target | Rule |
|---|---|---|
| Initials, Name | `staff.initials`, `first_name`, `last_name` | |
| Start Date, Last Day | `staff.hired_on`, `left_on` | `is_active` is computed from `left_on`, so it can never disagree |
| Price List: Service, Price, Per | `service.code`, `list_price`, `unit` | the service names are matched through `map_service`; species allowed come from `map_service_rule` (walks and boarding are dog-only) |

## Bookings sheet -> `booking`, `booking_pet`, `payment`

| Source column | Target | Rule |
|---|---|---|
| Booking # | `booking.legacy_booking_no` | kept for look-ups only: the old numbers repeat, so they are **not** the key |
| (sheet row) | `booking.legacy_source_row` | trace back to the workbook |
| Date, End Date | `booking.start_date`, `end_date` | `fn_parse_date`; outside 2020-01-01 .. cutover + 1 year -> `B_BAD_DATE`; end before start -> `B_END_BEFORE_START` |
| Client, Client Phone | `booking.client_id` | phone through `client_phone`; not found -> `B_UNKNOWN_CLIENT` |
| Pet(s) | `booking_pet` (one row per pet) | "Max & Bella", "Max, Bella", "Max/Bella", "Max + Bella", "Max and Bella" split with `JSON_TABLE`; every pet must belong to that client -> else `B_UNKNOWN_PET` |
| Service | `booking.service_id` | 22 spellings in `map_service`; unknown -> `B_UNKNOWN_SERVICE`; dog-only service for a cat -> `B_SPECIES_SERVICE` |
| Sitter | `booking.staff_id` | initials in any form (JD, J.D., jd); unknown -> `B_UNKNOWN_SITTER` |
| Nights/Visits | `booking.quantity` | visits are always 1; blank -> worked out from the dates (`B_QTY_DERIVED`, fixed) |
| Price | `booking.unit_price` | `fn_money` ("$55", "55.00"); missing or not a number -> `B_BAD_PRICE`; different from the list price -> loaded as typed, `B_PRICE_NOT_LIST` flagged |
| Total | not stored | `booking.amount` is a generated column (quantity x unit_price); a typed Total that disagrees -> `B_TOTAL_RECALC` (fixed) |
| Status | `booking.status` | `map_status`; blank -> Completed before the cutover date, Scheduled after (`B_STATUS_INFERRED`, fixed) |
| Paid?, Paid Date, Method | `payment` | one payment row per booking marked paid; `map_payment_method` (cc, credit, chk, ...) |
| Notes | not migrated | free text; a client or pet named "test" -> `B_TEST` rejected |

Exact copies of a row -> `B_DUP_ROW` **merged** into the first copy.
After loading, bookings where a pet had no current rabies record on the start date are flagged
`B_RABIES_NOT_CURRENT` for the owner to review (the new `sp_add_booking` refuses these).

## Exception actions

| Action | Meaning | Where it shows |
|---|---|---|
| REJECTED | row not loaded; needs a person to fix it | `results/rejected_rows.csv` with the original cells |
| MERGED | row was a duplicate; its data went into the kept row (`merged_into_row`) | `results/exception_log.csv` |
| FIXED | value repaired by a written rule | `results/exception_log.csv` |
| FLAGGED | loaded as is, but worth a human look | `results/exception_log.csv` |
