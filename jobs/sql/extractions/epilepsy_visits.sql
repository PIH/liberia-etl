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
creator int,
index_asc int,
index_desc int
);

-- encounter type and location names joined; emr_id, user entered and provider filled below, not looked up per row (P6)
INSERT INTO epilepsy_export(patient_id,encounter_id,encounter_datetime,encounter_type,encounter_location,date_entered,creator)
SELECT
e.patient_id,
e.encounter_id,
e.encounter_datetime,
et.name,
l.name,
e.date_created,
e.creator
FROM encounter e
LEFT OUTER JOIN encounter_type et ON et.encounter_type_id = e.encounter_type
LEFT OUTER JOIN location l ON l.location_id = e.location_id
WHERE e.encounter_type in (@epilepsyIntake, @epilepsyFollowup)
AND e.voided = 0;

create index epilepsy_export_ei on epilepsy_export(encounter_id);
create index epilepsy_export_pi on epilepsy_export(patient_id);
create index epilepsy_export_ci on epilepsy_export(creator);

-- emr_id: each patient's preferred, latest non-voided identifier of the type, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6)
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = '0bc545e0-f401-11e4-b939-0800200c9a66');
drop temporary table if exists temp_epilepsy_emr_id;
create temporary table temp_epilepsy_emr_id (patient_id int primary key, emr_id varchar(50));
insert into temp_epilepsy_emr_id (patient_id)
select distinct patient_id from epilepsy_export;

drop temporary table if exists temp_epilepsy_identifier;
create temporary table temp_epilepsy_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_epilepsy_emr_id p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_epilepsy_emr_id p
set p.emr_id =
	(select i.identifier from temp_epilepsy_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update epilepsy_export t
inner join temp_epilepsy_emr_id p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id;

-- user entered: the encounter creator's name, as encounter_creator(), looked up once per creator (P6)
drop temporary table if exists temp_epilepsy_creator;
create temporary table temp_epilepsy_creator (creator int, user_entered text, index (creator));
insert into temp_epilepsy_creator (creator)
select distinct creator from epilepsy_export;
-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_epilepsy_creator_name;
create temporary table temp_epilepsy_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_epilepsy_creator);
update temp_epilepsy_creator c
set c.user_entered =
	(select n.user_name from temp_epilepsy_creator_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

update epilepsy_export t
inner join temp_epilepsy_creator c on c.creator = t.creator
set t.user_entered = c.user_entered;

-- provider: the encounter's first non-voided provider that has a non-voided name (lowest encounter_provider_id),
-- with that name's lowest person_name_id, as provider() picks them, found once (P6)
drop temporary table if exists temp_epilepsy_provider_name;
create temporary table temp_epilepsy_provider_name (provider_id int primary key, person_name_id int)
select pv.provider_id, min(pn.person_name_id) as person_name_id
from provider pv
inner join person_name pn on pn.person_id = pv.person_id and pn.voided = 0
group by pv.provider_id;

drop temporary table if exists temp_epilepsy_first_provider;
create temporary table temp_epilepsy_first_provider (encounter_id int primary key, encounter_provider_id int)
select ep.encounter_id, min(ep.encounter_provider_id) as encounter_provider_id
from encounter_provider ep
inner join epilepsy_export t on t.encounter_id = ep.encounter_id
inner join temp_epilepsy_provider_name n on n.provider_id = ep.provider_id
where ep.voided = 0
group by ep.encounter_id;

update epilepsy_export t
inner join temp_epilepsy_first_provider f on f.encounter_id = t.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
inner join temp_epilepsy_provider_name n on n.provider_id = ep.provider_id
inner join person_name pn on pn.person_name_id = n.person_name_id
set t.encounter_provider = concat(pn.given_name, ' ', pn.family_name);

set @onset_date = concept_from_mapping('PIH','7538');
set @seizure_type = concept_from_mapping('PIH','12400');
set @disposition = concept_from_mapping('PIH','8620');
set @next_appointment = concept_from_mapping('PIH','5096');
set @medication = concept_from_mapping('PIH','10634');
set @seizures_since_last_visit = concept_from_mapping('PIH','14680');
set @seizure_count_past_month = concept_from_mapping('PIH','Number of seizures in the past month');
set @support_type = concept_from_mapping('PIH','2156');

-- the encounters' obs of these questions, copied once from obs and indexed (P6)
DROP TEMPORARY TABLE IF EXISTS temp_epilepsy_obs;
CREATE TEMPORARY TABLE temp_epilepsy_obs (index (encounter_id, concept_id, obs_datetime, obs_id), index (obs_id))
SELECT o.encounter_id, o.concept_id, o.obs_datetime, o.obs_id, o.value_coded, o.value_datetime, o.value_drug, o.value_numeric
FROM obs o
INNER JOIN epilepsy_export e ON e.encounter_id = o.encounter_id
WHERE o.concept_id in (@onset_date, @disposition, @next_appointment, @seizure_type, @medication,
  @seizures_since_last_visit, @seizure_count_past_month, @support_type)
AND o.voided = 0;

-- the latest obs of each single-answer question, picked once per encounter from the copy (P4, P6)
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

INSERT INTO temp_epilepsy_obs_pick (encounter_id)
SELECT s.encounter_id FROM epilepsy_export s;

-- (one temp_epilepsy_obs lookup per statement: a temporary table can't be opened twice in one)
UPDATE temp_epilepsy_obs_pick p
SET p.onset_obs_id =
   (SELECT o2.obs_id FROM temp_epilepsy_obs o2
    WHERE o2.encounter_id = p.encounter_id
    AND o2.concept_id = @onset_date
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1);

UPDATE temp_epilepsy_obs_pick p
SET p.disposition_obs_id =
   (SELECT o2.obs_id FROM temp_epilepsy_obs o2
    WHERE o2.encounter_id = p.encounter_id
    AND o2.concept_id = @disposition
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1);

UPDATE temp_epilepsy_obs_pick p
SET p.next_appointment_obs_id =
   (SELECT o2.obs_id FROM temp_epilepsy_obs o2
    WHERE o2.encounter_id = p.encounter_id
    AND o2.concept_id = @next_appointment
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1);

UPDATE temp_epilepsy_obs_pick p
SET p.seizures_since_last_visit_obs_id =
   (SELECT o2.obs_id FROM temp_epilepsy_obs o2
    WHERE o2.encounter_id = p.encounter_id
    AND o2.concept_id = @seizures_since_last_visit
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1);

UPDATE temp_epilepsy_obs_pick p
SET p.seizure_count_past_month_obs_id =
   (SELECT o2.obs_id FROM temp_epilepsy_obs o2
    WHERE o2.encounter_id = p.encounter_id
    AND o2.concept_id = @seizure_count_past_month
    ORDER BY o2.obs_datetime DESC, o2.obs_id DESC LIMIT 1);

-- onset date
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN temp_epilepsy_obs o ON o.obs_id = p.onset_obs_id
SET onset_date= CAST(o.value_datetime AS date);

-- disposition
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN temp_epilepsy_obs o ON o.obs_id = p.disposition_obs_id
SET disposition= concept_name(o.value_coded, 'en');

-- next appointment date
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN temp_epilepsy_obs o ON o.obs_id = p.next_appointment_obs_id
SET next_appointment= CAST(o.value_datetime AS date);

-- seizures since last visit (LIB-470)
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN temp_epilepsy_obs o ON o.obs_id = p.seizures_since_last_visit_obs_id
SET seizures_since_last_visit= concept_name(o.value_coded, 'en');

-- number of seizures in the past month (LIB-470)
UPDATE epilepsy_export s
INNER JOIN temp_epilepsy_obs_pick p ON p.encounter_id = s.encounter_id
INNER JOIN temp_epilepsy_obs o ON o.obs_id = p.seizure_count_past_month_obs_id
SET seizure_count_past_month= o.value_numeric;

-- general_seizure_type and medications: grouped from the copy (P6)

UPDATE epilepsy_export s
INNER JOIN (
  SELECT encounter_id,
         group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') AS seizure_types
  FROM temp_epilepsy_obs
  WHERE concept_id = @seizure_type
  GROUP BY encounter_id) g ON g.encounter_id = s.encounter_id
SET s.general_seizure_type = g.seizure_types;

UPDATE epilepsy_export s
INNER JOIN (
  SELECT o.encounter_id,
         group_concat(distinct d.name order by d.name separator ' | ') AS drug_names
  FROM temp_epilepsy_obs o
  LEFT OUTER JOIN drug d ON d.drug_id = o.value_drug -- as drugName(), joined (P6)
  WHERE o.concept_id = @medication
  GROUP BY o.encounter_id) g ON g.encounter_id = s.encounter_id
SET s.medications = g.drug_names;

-- patient support type (LIB-470)
UPDATE epilepsy_export s
INNER JOIN (
  SELECT encounter_id,
         group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') AS support_types
  FROM temp_epilepsy_obs
  WHERE concept_id = @support_type
  GROUP BY encounter_id) g ON g.encounter_id = s.encounter_id
SET s.support_type = g.support_types;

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
