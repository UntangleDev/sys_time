CREATE EXTENSION IF NOT EXISTS btree_gist;

-- pentimento:split
CREATE SCHEMA IF NOT EXISTS pentimento;

-- pentimento:split
CREATE OR REPLACE FUNCTION pentimento.as_of()
RETURNS timestamptz
LANGUAGE sql
STABLE
PARALLEL SAFE
SET search_path = pg_catalog
AS $function$
  SELECT COALESCE(
    NULLIF(current_setting('pentimento.as_of', true), '')::timestamptz,
    transaction_timestamp()
  )
$function$;

-- pentimento:split
CREATE OR REPLACE FUNCTION pentimento.archive_row()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $function$
DECLARE
  history_table regclass :=
    format('%I.%I', TG_TABLE_SCHEMA, TG_ARGV[0])::regclass;
  current_transaction xid8 := pg_current_xact_id();
  changed_at timestamptz;
  archived record;
  argument_index integer;
  primary_key_column text;
  primary_key_changed boolean;
BEGIN
  /*
   * The database owns both system columns. A default alone would let callers
   * manufacture history by supplying their own period.
   */
  IF TG_OP = 'INSERT' THEN
    NEW.sys_period := tstzrange(transaction_timestamp(), NULL, '[)');
    NEW.sys_transaction_id := current_transaction;
    RETURN NEW;
  END IF;

  /*
   * Version queries use the primary key as entity identity. Letting it change
   * would split one lineage into two unrelated histories.
   */
  IF TG_OP = 'UPDATE' AND TG_NARGS > 1 THEN
    FOR argument_index IN 1..(TG_NARGS - 1) LOOP
      primary_key_column := TG_ARGV[argument_index];

      EXECUTE format(
        'SELECT ($1).%I IS DISTINCT FROM ($2).%I',
        primary_key_column,
        primary_key_column
      )
      INTO primary_key_changed
      USING OLD, NEW;

      IF primary_key_changed THEN
        RAISE EXCEPTION
          'pentimento primary key %.% may not be changed',
          TG_TABLE_SCHEMA,
          primary_key_column
          USING ERRCODE = '27000';
      END IF;
    END LOOP;
  END IF;

  /*
   * Transaction start time is not transaction identity: an older transaction
   * can overwrite a row committed by a newer one. The stored top-level xid
   * distinguishes that case from a genuine second write in this transaction.
   */
  IF OLD.sys_transaction_id = current_transaction THEN
    IF TG_OP = 'UPDATE' THEN
      NEW.sys_period := OLD.sys_period;
      NEW.sys_transaction_id := current_transaction;
      RETURN NEW;
    END IF;

    RETURN OLD;
  END IF;

  /*
   * One transaction normally gives every changed row one boundary. An older
   * transaction can acquire a row written by a newer one, so clamp that
   * exceptional boundary just beyond the predecessor instead of reversing it.
   */
  changed_at :=
    GREATEST(
      transaction_timestamp(),
      lower(OLD.sys_period) + interval '1 microsecond'
    );
  archived := OLD;
  archived.sys_period := tstzrange(lower(OLD.sys_period), changed_at, '[)');

  EXECUTE format('INSERT INTO %s SELECT ($1).*', history_table) USING archived;

  IF TG_OP = 'UPDATE' THEN
    NEW.sys_period := tstzrange(changed_at, NULL, '[)');
    NEW.sys_transaction_id := current_transaction;
    RETURN NEW;
  END IF;

  RETURN OLD;
END
$function$;

-- pentimento:split
CREATE OR REPLACE FUNCTION pentimento.close_history_period()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $function$
BEGIN
  /*
   * archive_row supplies the exact boundary shared with the new live version.
   * Direct inserts still receive a closed period.
   */
  IF upper_inf(NEW.sys_period) THEN
    NEW.sys_period := tstzrange(
      lower(NEW.sys_period),
      GREATEST(
        transaction_timestamp(),
        lower(NEW.sys_period) + interval '1 microsecond'
      ),
      '[)'
    );
  END IF;

  RETURN NEW;
END
$function$;

-- pentimento:split
CREATE OR REPLACE FUNCTION pentimento.reject_history_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $function$
BEGIN
  RAISE EXCEPTION
    'pentimento history table %.% is append-only',
    TG_TABLE_SCHEMA,
    TG_TABLE_NAME
    USING ERRCODE = '55000';
END
$function$;
