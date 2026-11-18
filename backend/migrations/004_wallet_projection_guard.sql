-- Wallets are projections of ledger entries, not a separately editable balance.
CREATE FUNCTION assistant.guard_wallet_projection() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP='INSERT' AND (NEW.available_seconds<>0 OR NEW.reserved_seconds<>0) THEN
    RAISE EXCEPTION 'new wallet must start at zero';
  END IF;
  IF TG_OP='UPDATE' AND (NEW.available_seconds<>OLD.available_seconds OR NEW.reserved_seconds<>OLD.reserved_seconds)
    AND pg_trigger_depth()<2 THEN
    RAISE EXCEPTION 'wallet balance changes require a ledger entry';
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER guard_wallet_projection BEFORE INSERT OR UPDATE ON assistant.wallets
  FOR EACH ROW EXECUTE FUNCTION assistant.guard_wallet_projection();
CREATE TRIGGER protect_credit_truncate BEFORE TRUNCATE ON assistant.credit_ledger
  FOR EACH STATEMENT EXECUTE FUNCTION assistant.protect_credit_entry();
