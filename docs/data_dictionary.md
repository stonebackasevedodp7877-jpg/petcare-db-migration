# Data dictionary

The 10 tables the business uses after the migration (`sql/01_schema.sql`).
Staging (`stg_*`), mapping (`map_*`), work (`wrk_*`) and log tables (`migration_run`, `migration_exception`) are described in `sql/02_staging_and_mapping.sql`.

## client

One row per customer household. `phone` is the current number.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `client_id` | int unsigned | no | PK | auto number |
| `first_name` | varchar(40) | no |  |  |
| `last_name` | varchar(40) | no | index |  |
| `phone` | char(10) | no | unique |  |
| `email` | varchar(100) | yes | unique |  |
| `street` | varchar(80) | yes |  |  |
| `city` | varchar(40) | yes |  |  |
| `state` | char(2) | no |  | default LA |
| `zip` | char(5) | yes |  |  |
| `client_since` | date | no |  |  |

- CHECK `ck_client_phone`: `regexp_like(phone,'^[0-9]{10}$')`
- CHECK `ck_client_zip`: `((zip is null) or regexp_like(zip,'^[0-9]{5}$'))`
- CHECK `ck_client_email`: `((email is null) or regexp_like(email,'^[a-z0-9._%+-]+@[a-z0-9.-]+[.][a-z]{2,}$'))`

## client_phone

Every phone number a client has used, so old numbers in the sheet still find the right client.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `phone` | char(10) | no | PK |  |
| `client_id` | int unsigned | no | index |  |
| `is_current` | tinyint(1) | no |  |  |

- FK `fk_client_phone_client`: (client_id) -> client (client_id)

## pet

One row per pet. A pet belongs to exactly one client.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `pet_id` | int unsigned | no | PK | auto number |
| `client_id` | int unsigned | no | index |  |
| `name` | varchar(40) | no |  |  |
| `species` | enum('Dog','Cat') | no |  |  |
| `breed` | varchar(40) | yes |  |  |
| `birth_date` | date | yes |  |  |
| `birth_date_is_estimate` | tinyint(1) | no |  | default 0 |
| `weight_lb` | decimal(5,1) | yes |  |  |
| `sex` | enum('M','F') | yes |  |  |
| `is_fixed` | tinyint(1) | yes |  |  |

- FK `fk_pet_client`: (client_id) -> client (client_id)
- CHECK `ck_pet_weight`: `((weight_lb is null) or ((weight_lb > 0) and (weight_lb < 300)))`

## vaccine

The vaccines the business tracks, and which ones are required for any booking or for boarding.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `vaccine_id` | tinyint unsigned | no | PK |  |
| `code` | varchar(12) | no | unique |  |
| `name` | varchar(40) | no |  |  |
| `required_for_all` | tinyint(1) | no |  |  |
| `required_for_boarding` | tinyint(1) | no |  |  |

## pet_vaccination

The latest expiry date of each vaccine for each pet.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `pet_id` | int unsigned | no | PK |  |
| `vaccine_id` | tinyint unsigned | no | PK |  |
| `expires_on` | date | no | index |  |

- FK `fk_vax_pet`: (pet_id) -> pet (pet_id)
- FK `fk_vax_vaccine`: (vaccine_id) -> vaccine (vaccine_id)

## staff

Sitters, including people who have left (their past bookings still point to them).

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `staff_id` | smallint unsigned | no | PK | auto number |
| `initials` | varchar(3) | no | unique |  |
| `first_name` | varchar(40) | no |  |  |
| `last_name` | varchar(40) | no |  |  |
| `hired_on` | date | no |  |  |
| `left_on` | date | yes |  |  |
| `is_active` | tinyint(1) | yes |  | computed: (left_on is null) |

- CHECK `ck_staff_dates`: `((left_on is null) or (left_on >= hired_on))`

## service

The price list: what is sold, the unit (visit or night), the list price, and which species it is for.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `service_id` | tinyint unsigned | no | PK | auto number |
| `code` | varchar(10) | no | unique |  |
| `name` | varchar(40) | no | unique |  |
| `unit` | enum('visit','night') | no |  |  |
| `list_price` | decimal(7,2) | no |  |  |
| `allows_dogs` | tinyint(1) | no |  |  |
| `allows_cats` | tinyint(1) | no |  |  |

- CHECK `ck_service_price`: `(list_price >= 0)`
- CHECK `ck_service_species`: `((0 <> allows_dogs) or (0 <> allows_cats))`

## booking

One row per job. `amount` is computed by MySQL, so it cannot disagree with quantity x price.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `booking_id` | int unsigned | no | PK | auto number |
| `client_id` | int unsigned | no | index |  |
| `service_id` | tinyint unsigned | no | index |  |
| `staff_id` | smallint unsigned | no | index |  |
| `start_date` | date | no | index |  |
| `end_date` | date | no |  |  |
| `quantity` | smallint unsigned | no |  |  |
| `unit_price` | decimal(7,2) | no |  |  |
| `amount` | decimal(9,2) | yes |  | computed: (quantity * unit_price) |
| `status` | enum('Scheduled','Completed','Cancelled') | no | index | default Scheduled |
| `legacy_booking_no` | varchar(12) | yes |  |  |
| `legacy_source_row` | int | yes |  |  |
| `created_at` | timestamp | no |  | computed:  |

- FK `fk_booking_client`: (client_id) -> client (client_id)
- FK `fk_booking_service`: (service_id) -> service (service_id)
- FK `fk_booking_staff`: (staff_id) -> staff (staff_id)
- CHECK `ck_booking_dates`: `(end_date >= start_date)`
- CHECK `ck_booking_qty`: `(quantity > 0)`
- CHECK `ck_booking_price`: `(unit_price >= 0)`

## booking_pet

Which pets a booking covers. `client_id` is repeated so two composite foreign keys can make sure the pets belong to the booking's client.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `booking_id` | int unsigned | no | PK |  |
| `pet_id` | int unsigned | no | PK |  |
| `client_id` | int unsigned | no |  |  |

- FK `fk_bp_booking`: (booking_id,client_id) -> booking (booking_id,client_id)
- FK `fk_bp_pet`: (pet_id,client_id) -> pet (pet_id,client_id)

## payment

Money received for a booking. A trigger refuses payments for unfinished bookings and overpayments.

| Column | Type | Null | Key | Notes |
|---|---|---|---|---|
| `payment_id` | int unsigned | no | PK | auto number |
| `booking_id` | int unsigned | no | index |  |
| `paid_on` | date | no | index |  |
| `amount` | decimal(9,2) | no |  |  |
| `method` | enum('Cash','Card','Venmo','Zelle','Check') | yes |  |  |

- FK `fk_payment_booking`: (booking_id) -> booking (booking_id)
- CHECK `ck_payment_amount`: `(amount > 0)`
