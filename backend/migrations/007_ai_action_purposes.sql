-- Existing answer metadata and budgets now cover every simulated AI purpose.
ALTER TABLE assistant.answer_requests ADD COLUMN purpose text NOT NULL DEFAULT 'answer'
  CHECK (purpose IN ('answer','classify','draft','prewarm','summary','screen'));
