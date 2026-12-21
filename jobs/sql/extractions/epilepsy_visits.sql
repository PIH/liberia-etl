SET @partition = '${partitionNum}';
SET @locale = GLOBAL_PROPERTY_VALUE('default_locale', 'en');
SELECT encounter_type_id INTO @epilepsyFollowup FROM encounter_type et WHERE uuid='74e06462-243e-4fad-8d7c-0bb3921322f1';
SELECT encounter_type_id INTO @epilepsyIntake FROM encounter_type et WHERE uuid='7336a05e-4bd1-4e52-81c1-207697afc868';

DROP TABLE IF EXISTS epilepsy_export;
CREATE TEMPORARY TABLE epilepsy_export (
patient_id int,
emr_id varchar(255),
encounter_id int,
encounter_datetime datetime,
encounter_location varchar(255),
date_entered date,	
encounter_type varchar(255),
user_entered varchar(255),
encounter_provider varchar(255),
onset_date date,
general_seizure_type varchar(500),
disposition varchar(255),
medications varchar(500),
next_appointment date,
seizures_since_last_visit varchar(255),
seizure_count_past_month int,
support_type varchar(500),
index_asc int,
index_desc int
);

INSERT INTO epilepsy_export(patient_id,emr_id,encounter_id,encounter_datetime,encounter_type,encounter_location,date_entered,user_entered,encounter_provider)
SELECT
patient_id,
patient_identifier(patient_id, '0bc545e0-f401-11e4-b939-0800200c9a66'),
encounter_id,
encounter_datetime,
encounter_type_name_from_id(encounter_type),
encounter_location_name(encounter_id),
date_created,
encounter_creator(encounter_id),
provider(encounter_id)
FROM encounter
WHERE encounter_type in (@epilepsyIntake, @epilepsyFollowup)
AND voided = 0;

create index epilepsy_export_ei on epilepsy_export(encounter_id);

set @onset_date = concept_from_mapping('PIH','7538');
set @seizure_type = concept_from_mapping('PIH','12400');
set @disposition = concept_from_mapping('PIH','8620');
set @next_appointment = concept_from_mapping('PIH','5096');
set @medication = concept_from_mapping('PIH','10634');
set @seizures_since_last_visit = concept_from_mapping('PIH','14680');
set @seizure_count_past_month = concept_from_mapping('PIH','Number of seizures in the past month');

-- the latest obs of each single-answer question, picked once per encounter (P4)
DROP TEMPORARY TABLE IF EXISTS temp_epilepsy_obs_pick;
CREATE TEMPORARY TABLE temp_epilepsy_obs_pick (
encounter_id int,
onset_obs_id int,
disposition_obs_id int,
next_appointment_obs_id int,
seizures_since_last_visit_obs_id int,
seizure_count_past_month_obs_id int,
index (encounter_id)
);

INSERT INTO temp_epilepsy_obs_pick (encounter_id, onset_obs_id, disposition_obs_id, next_appointment_obs_id,
    seizures_since_last_visit_obs_id, seizure_count_past_month_obs_id)
SELECT s.encounter_id,
   (SELECT o2.obs_id FROM obs o2
    WHERE o2.encounter_id = s.encounter_id
    AND o2.concept_id = @onset_date
    AND o2.obs_group_id IS NULL
    AND o2.voided = 0
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1),
   (SELECT o2.obs_id FROM obs o2
    WHERE o2.encounter_id = s.encounter_id
    AND o2.concept_id = @disposition
    AND o2.voided = 0
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1),
   (SELECT o2.obs_id FROM obs o2
    WHERE o2.encounter_id = s.encounter_id
    AND o2.concept_id = @next_appointment
    AND o2.voided = 0
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1),
   (SELECT o2.obs_id FROM obs o2
    WHERE o2.encounter_id = s.encounter_id
    AND o2.concept_id = @seizures_since_last_visit
    AND o2.voided = 0
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1),
   (SELECT o2.obs_id FROM obs o2
    WHERE o2.encounter_id = s.encounter_id
    AND o2.concept_id = @seizure_count_past_month
    AND o2.voided = 0
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1)
FROM epilepsy_export s;

-- onset date: top-level obs only, so the complication dates saved to the same concept
-- inside the complication obs groups are ignored (LIB-473)
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN obs o ON o.obs_id = p.onset_obs_id
SET onset_date= CAST(o.value_datetime AS date);

-- disposition
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN obs o ON o.obs_id = p.disposition_obs_id
SET disposition= value_coded_name(o.obs_id,'en');

-- next appointment date
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN obs o ON o.obs_id = p.next_appointment_obs_id
SET next_appointment= CAST(o.value_datetime AS date);

-- general_seizure_type and medications: the encounters' answers copied once, then grouped (P6)
DROP TEMPORARY TABLE IF EXISTS temp_epilepsy_obs_list;
CREATE TEMPORARY TABLE temp_epilepsy_obs_list
SELECT o.encounter_id, o.concept_id, o.obs_id, o.value_drug
FROM obs o
INNER JOIN epilepsy_export e ON e.encounter_id = o.encounter_id
WHERE o.concept_id in (@seizure_type, @medication)
AND o.voided = 0;

UPDATE epilepsy_export s
INNER JOIN (
  SELECT encounter_id,
         group_concat(distinct value_coded_name(obs_id,'en') order by value_coded_name(obs_id,'en') separator ' | ') AS seizure_types
  FROM temp_epilepsy_obs_list
  WHERE concept_id = @seizure_type
  GROUP BY encounter_id) g ON g.encounter_id = s.encounter_id
SET s.general_seizure_type = g.seizure_types;

UPDATE epilepsy_export s
INNER JOIN (
  SELECT encounter_id,
         group_concat(distinct drugName(value_drug) order by drugName(value_drug) separator ' | ') AS drug_names
  FROM temp_epilepsy_obs_list
  WHERE concept_id = @medication
  GROUP BY encounter_id) g ON g.encounter_id = s.encounter_id
SET s.medications = g.drug_names;

-- seizures since last visit (LIB-470)
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN obs o ON o.obs_id = p.seizures_since_last_visit_obs_id
SET seizures_since_last_visit= value_coded_name(o.obs_id,'en');

-- number of seizures in the past month (LIB-470)
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN obs o ON o.obs_id = p.seizure_count_past_month_obs_id
SET seizure_count_past_month= o.value_numeric;

-- patient support type (LIB-470)
UPDATE epilepsy_export s
SET support_type =(
SELECT group_concat(distinct value_coded_name(o.obs_id,'en') order by value_coded_name(o.obs_id,'en') separator ' | ')
FROM obs o
WHERE o.encounter_id =s.encounter_id
AND o.concept_id = concept_from_mapping('PIH','2156')
AND o.voided =0
);

-- index_asc / index_desc = 1 + the number of the patient's encounters that come before it in that order,
-- counted against a copy (a temporary table can't be opened twice in one statement)
DROP TEMPORARY TABLE IF EXISTS temp_encounter_index_order;
CREATE TEMPORARY TABLE temp_encounter_index_order (INDEX (patient_id, encounter_datetime, encounter_id))
SELECT patient_id, encounter_datetime, encounter_id FROM epilepsy_export;

UPDATE epilepsy_export t
SET t.index_asc =
    (SELECT count(*) FROM temp_encounter_index_order c
     WHERE c.patient_id = t.patient_id
       AND (c.encounter_datetime < t.encounter_datetime
            OR (c.encounter_datetime = t.encounter_datetime AND c.encounter_id < t.encounter_id))) + 1;

UPDATE epilepsy_export t
SET t.index_desc =
    (SELECT count(*) FROM temp_encounter_index_order c
     WHERE c.patient_id = t.patient_id
       AND (c.encounter_datetime > t.encounter_datetime
            OR (c.encounter_datetime = t.encounter_datetime AND c.encounter_id > t.encounter_id))) + 1;

SELECT
    concat(@partition,"-",patient_id) patient_id,
    emr_id,
    concat(@partition,"-",encounter_id) encounter_id,
    encounter_type,
    CAST(encounter_datetime AS date) encounter_date,
    encounter_provider AS provider_name,
    encounter_location,
    onset_date,
    general_seizure_type,
    seizures_since_last_visit,
    seizure_count_past_month,
    support_type,
    medications,
    disposition,
    next_appointment AS next_appointment_date,
    date_entered,
    user_entered,
    index_asc,
    index_desc
FROM epilepsy_export;
