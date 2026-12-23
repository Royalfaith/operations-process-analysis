-- =====================================================================
-- Operations & Process Analysis: BPI Challenge 2012 loan applications
-- File 01 of 04: create database, staging tables and cleaned tables.
-- Run this first in MySQL Workbench (MySQL 8.x recommended: window
-- functions and CTEs are used in 03_analysis_queries.sql).
-- Source: BPI Challenge 2012 event log (van Dongen, 2012; 4TU.ResearchData)
--         DOI: 10.4121/uuid:3926db30-f712-4394-aebc-75976070e91f
-- =====================================================================

CREATE DATABASE IF NOT EXISTS operations_process
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE operations_process;

-- ---------------------------------------------------------------------
-- Staging tables: exactly as imported from the processed CSVs.
-- event_log.csv = flattened XES event log (262,200 events).
--   Columns missing in the source log (e.g. org:resource on 18,010
--   events) are stored as 'UNKNOWN': see 02_import_and_clean_data.sql.
-- case_log.csv  = the case table (13,087 applications) exported for
--   convenience / Excel. It is loaded here ONLY as a reference copy;
--   the analysis table case_log is built from event_log in 02.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS event_log_staging;
CREATE TABLE event_log_staging (
  case_id      VARCHAR(50),
  amount_req   VARCHAR(50),
  reg_date     VARCHAR(60),
  event_index  VARCHAR(50),
  activity     VARCHAR(80),
  lifecycle    VARCHAR(30),
  resource     VARCHAR(50),
  event_ts     VARCHAR(60)
) ENGINE = InnoDB;

DROP TABLE IF EXISTS case_log_staging;
CREATE TABLE case_log_staging (
  case_id            VARCHAR(50),
  amount_req         VARCHAR(50),
  reg_date           VARCHAR(60),
  start_ts           VARCHAR(60),
  end_ts             VARCHAR(60),
  duration_days      VARCHAR(50),
  outcome            VARCHAR(60),
  n_events           VARCHAR(50),
  n_resources        VARCHAR(50),
  variant            TEXT,
  n_nabellen_starts  VARCHAR(50),
  service_days_total VARCHAR(50),
  amount_band        VARCHAR(30),
  has_repeat_w       VARCHAR(20)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- Cleaned event log: typed columns + a few generated helpers.
-- Timestamps: the CSVs store UTC ISO-8601 ('2011-10-01 00:38:44.546+00:00').
-- In 02 they are truncated to whole seconds ('2011-10-01 00:38:44').
-- All times are then consistently UTC; sub-second precision is not
-- needed for waits measured in days/hours.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS event_log;
CREATE TABLE event_log (
  case_id        BIGINT       NOT NULL,
  amount_req     DECIMAL(12,2),
  reg_date       DATETIME,
  event_index    INT          NOT NULL,
  activity       VARCHAR(60)  NOT NULL,
  lifecycle      VARCHAR(20)  NOT NULL,   -- SCHEDULE / START / COMPLETE
  resource       VARCHAR(20)  NOT NULL DEFAULT 'UNKNOWN',  -- '112' = automated system
  event_ts       DATETIME     NOT NULL,
  activity_prefix CHAR(2) GENERATED ALWAYS AS (LEFT(activity, 2)) STORED,  -- A_ / O_ / W_
  is_work_item   TINYINT GENERATED ALWAYS AS (activity LIKE 'W\_%') STORED,
  KEY idx_case_order (case_id, event_index),
  KEY idx_activity   (activity, lifecycle),
  KEY idx_ts         (event_ts)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------
-- Cleaned case log: one row per loan application.
-- outcome derivation (applied in 02, from the events of each case):
--   A_ACTIVATED present -> 'Approved (activated)'
--   else A_DECLINED     -> 'Declined'
--   else A_CANCELLED    -> 'Cancelled'
--   else                -> 'Open (no terminal state)'  (right-censored)
-- Priority matters: a case can log several A_ states; activation is the
-- successful end state, so it is tested first.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS case_log;
CREATE TABLE case_log (
  case_id            BIGINT NOT NULL PRIMARY KEY,
  amount_req         DECIMAL(12,2),
  amount_band        VARCHAR(20),
  reg_date           DATETIME,
  start_ts           DATETIME,
  end_ts             DATETIME,
  duration_days      DECIMAL(12,4),   -- last event - first event, in days
  outcome            VARCHAR(40) NOT NULL,
  n_events           INT,
  n_resources        INT,             -- distinct resources excl. 'UNKNOWN'; incl. system 112
  variant            TEXT,            -- full activity sequence, ' > ' separated
  n_nabellen_starts  INT,             -- W_Nabellen offertes STARTs ('chase the offer')
  service_days_total DECIMAL(12,4),   -- sum of START->next COMPLETE times (built in 02, method in Q4)
  has_repeat_w       TINYINT,         -- 1 if any W_ activity completed >1x in the case
  KEY idx_outcome (outcome),
  KEY idx_band    (amount_band)
) ENGINE = InnoDB;
