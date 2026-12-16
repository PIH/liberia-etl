-- Set partition parameter
-- set @startDate = '2021-01-01';
-- set @endDate = '2021-01-31';
SET @partition = '${partitionNum}';
SET @locale = GLOBAL_PROPERTY_VALUE('default_locale', 'en');

-- Create temporary table for all diagnoses
DROP TEMPORARY TABLE IF EXISTS all_diagnosis;
CREATE TEMPORARY TABLE all_diagnosis (
    patient_id           INT,
    patient_primary_id   VARCHAR(50),
    loc_registered       VARCHAR(255),
    unknown_patient      boolean,
    gender               VARCHAR(50),
    age_at_encounter     INT,
    district             VARCHAR(255),
    chiefdom             VARCHAR(255),
    encounter_id         INT,
    encounter_location   VARCHAR(255),
    obs_id               INT,
    obs_group_id         INT,
    value_text           TEXT, 
    obs_datetime         DATETIME,
    entered_by           VARCHAR(255),
    provider             VARCHAR(255),
    diagnosis_entered    TEXT,
    dx_order             VARCHAR(255),
    certainty            VARCHAR(255),
    coded                VARCHAR(255),
    diagnosis_concept    INT,
    diagnosis_coded_en   VARCHAR(255),
    icd10_code           VARCHAR(255),
    notifiable           INT,
    urgent               INT,
    womens_health        INT,
    psychological        INT,
    pediatric            INT,
    outpatient           INT,
    ncd                  INT,
    non_diagnosis        INT,
    ed                   INT,
    age_restricted       INT,
    oncology             INT,
    date_created         DATETIME,
    retrospective        INT,
    visit_id             INT,
    birthdate            DATE,
    birthdate_estimated  BIT,
    encounter_type       VARCHAR(255),
    index_asc            INT,
    index_desc           INT
);

-- Set concept mappings
SET @coded_dx = concept_from_mapping('PIH', '3064');
SET @non_coded_dx = concept_from_mapping('PIH', '7416');

-- Insert into all_diagnosis
INSERT INTO all_diagnosis (
    patient_id,
    encounter_id,
    obs_id,
    diagnosis_concept,
    obs_group_id,
    obs_datetime,
    date_created,
    value_text
)
SELECT
    o.person_id,
    o.encounter_id,
    o.obs_id,
    o.value_coded,
    o.obs_group_id,
    o.obs_datetime,
    o.date_created,
    o.value_text
FROM obs o
WHERE concept_id IN (@coded_dx, @non_coded_dx)
  AND o.voided = 0;

-- Indexes
CREATE INDEX all_diagnosis_e ON all_diagnosis(encounter_id);
CREATE INDEX all_diagnosis_p ON all_diagnosis(patient_id);
CREATE INDEX all_diagnosis_dc ON all_diagnosis(diagnosis_concept);
CREATE INDEX all_diagnosis_ogi ON all_diagnosis(obs_group_id);

-- Patient-level information
DROP TEMPORARY TABLE IF EXISTS temp_dx_patient;
CREATE TEMPORARY TABLE temp_dx_patient (
    patient_id           INT(11),
    patient_primary_id   VARCHAR(50),
    loc_registered       VARCHAR(255),
    unknown_patient      boolean,
    gender               VARCHAR(50),
    district             VARCHAR(255),
    chiefdom             VARCHAR(255),
    birthdate            DATETIME,
    birthdate_estimated  BIT
);

INSERT INTO temp_dx_patient(patient_id)
SELECT DISTINCT patient_id FROM all_diagnosis;

CREATE INDEX temp_dx_patient_pi ON temp_dx_patient(patient_id);

-- Populate patient info: each value found once for all patients, not looked up per patient (P6)
-- emr_id: each patient's preferred, latest non-voided primary identifier, as patient_identifier() picks it,
-- picked per patient from an indexed copy of the identifiers
set @primary_emr_id = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id);
DROP TEMPORARY TABLE IF EXISTS temp_dx_identifier;
CREATE TEMPORARY TABLE temp_dx_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
SELECT i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
FROM patient_identifier i
INNER JOIN temp_dx_patient p ON p.patient_id = i.patient_id
WHERE i.identifier_type = @emr_id_type
AND i.voided = 0;

UPDATE temp_dx_patient p
SET p.patient_primary_id =
	(SELECT i.identifier FROM temp_dx_identifier i
	WHERE i.patient_id = p.patient_id
	ORDER BY i.preferred DESC, i.date_created DESC, i.patient_identifier_id DESC LIMIT 1);

-- location registered: the location of the patient's latest (by encounter_datetime, then encounter_id) non-voided
-- registration encounter, the one all_patients reports
SELECT encounter_type_id INTO @reg_encounter_type FROM encounter_type WHERE uuid = '873f968a-73a8-4f9c-ac78-9f4778b751b6';
UPDATE temp_dx_patient t
INNER JOIN (SELECT e.patient_id, max(e.encounter_id) AS encounter_id
	FROM encounter e
	INNER JOIN (SELECT e2.patient_id, max(e2.encounter_datetime) AS latest_datetime
		FROM encounter e2
		WHERE e2.encounter_type = @reg_encounter_type
		AND e2.voided = 0
		GROUP BY e2.patient_id) l ON l.patient_id = e.patient_id AND l.latest_datetime = e.encounter_datetime
	WHERE e.encounter_type = @reg_encounter_type
	AND e.voided = 0
	GROUP BY e.patient_id) r ON r.patient_id = t.patient_id
INNER JOIN encounter e ON e.encounter_id = r.encounter_id
LEFT OUTER JOIN location l ON l.location_id = e.location_id
SET t.loc_registered = l.name;

-- unknown patient: a non-voided 'Unknown patient' attribute of any value, as unknown_patient()
SELECT person_attribute_type_id INTO @unknown_patient_type FROM person_attribute_type WHERE name = 'Unknown patient';
UPDATE temp_dx_patient t
INNER JOIN (SELECT DISTINCT a.person_id
	FROM person_attribute a
	WHERE a.person_attribute_type_id = @unknown_patient_type
	AND a.voided = 0) u ON u.person_id = t.patient_id
SET t.unknown_patient = 1;

-- gender (non-voided person, as gender()), birthdate
UPDATE temp_dx_patient t
JOIN person p ON p.person_id = t.patient_id
SET t.gender = if(p.voided = 0, p.gender, null),
    t.birthdate = p.birthdate,
    t.birthdate_estimated = p.birthdate_estimated;

-- district and chiefdom: each patient's preferred, latest non-voided address, as person_address_county_district() picks it
DROP TEMPORARY TABLE IF EXISTS temp_dx_address;
CREATE TEMPORARY TABLE temp_dx_address (index (patient_id, preferred, date_created, person_address_id))
SELECT a.person_id AS patient_id, a.preferred, a.date_created, a.person_address_id, a.county_district, a.state_province
FROM person_address a
INNER JOIN temp_dx_patient p ON p.patient_id = a.person_id
WHERE a.voided = 0;

DROP TEMPORARY TABLE IF EXISTS temp_dx_address_pick;
CREATE TEMPORARY TABLE temp_dx_address_pick (patient_id int primary key, person_address_id int);
INSERT INTO temp_dx_address_pick (patient_id)
SELECT patient_id FROM temp_dx_patient;

UPDATE temp_dx_address_pick p
SET p.person_address_id =
	(SELECT a.person_address_id FROM temp_dx_address a
	WHERE a.patient_id = p.patient_id
	ORDER BY a.preferred DESC, a.date_created DESC, a.person_address_id DESC LIMIT 1);

UPDATE temp_dx_patient t
INNER JOIN temp_dx_address_pick p ON p.patient_id = t.patient_id
INNER JOIN person_address a ON a.person_address_id = p.person_address_id
SET t.district = a.county_district,
    t.chiefdom = a.state_province;

UPDATE all_diagnosis d 
inner join temp_dx_patient t on t.patient_id = d.patient_id
set d.patient_primary_id = t.patient_primary_id,
	d.loc_registered = t.loc_registered,
	d.unknown_patient = t.unknown_patient,
	d.gender = t.gender,
	d.district = t.district,
	d.chiefdom = t.chiefdom,
	d.birthdate = t.birthdate,
	d.birthdate_estimated = t.birthdate_estimated;

-- Encounter-level information
DROP TEMPORARY TABLE IF EXISTS temp_dx_encounter;
CREATE TEMPORARY TABLE temp_dx_encounter (
    patient_id           INT(11),
    encounter_id         INT(11),
    encounter_location   VARCHAR(255),
    age_at_encounter     INT(3),
    entered_by           VARCHAR(255),
    provider             VARCHAR(255),
    date_created         DATETIME,
    retrospective        INT(1),
    visit_id             INT(11),
    encounter_type       VARCHAR(255),
    creator              INT(11)
);

INSERT INTO temp_dx_encounter(patient_id, encounter_id)
SELECT DISTINCT patient_id, encounter_id FROM all_diagnosis;

CREATE INDEX temp_dx_encounter_ei ON temp_dx_encounter(encounter_id);

-- Populate encounter info, joined rather than looked up per encounter (P6)
-- location (as encounter_location_name()), age (as age_at_enc(): null if the obs person isn't the encounter's
-- patient), encounter type (as encounterName(), which skips retired types)
UPDATE temp_dx_encounter t
JOIN encounter e ON e.encounter_id = t.encounter_id
LEFT OUTER JOIN location l ON l.location_id = e.location_id
LEFT OUTER JOIN person p ON p.person_id = e.patient_id AND p.person_id = t.patient_id
LEFT OUTER JOIN encounter_type et ON et.encounter_type_id = e.encounter_type AND et.retired = 0
SET t.encounter_location = l.name,
    t.age_at_encounter = TIMESTAMPDIFF(YEAR, p.birthdate, e.encounter_datetime),
    t.visit_id = e.visit_id,
    t.encounter_type = et.name,
    t.date_created = e.date_created,
    t.creator = e.creator;

-- entered by: the creator's preferred, latest non-voided name, as person_name(), looked up once per user
DROP TEMPORARY TABLE IF EXISTS temp_dx_creator;
CREATE TEMPORARY TABLE temp_dx_creator (creator int primary key, entered_by text);
INSERT INTO temp_dx_creator (creator)
SELECT DISTINCT creator FROM temp_dx_encounter WHERE creator IS NOT NULL;

-- each user's preferred, latest non-voided name, as person_name() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_dx_creator_name;
create temporary table temp_dx_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_dx_creator);
update temp_dx_creator c
set c.entered_by =
	(select n.user_name from temp_dx_creator_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

CREATE INDEX temp_dx_encounter_ci ON temp_dx_encounter(creator);

UPDATE temp_dx_encounter t
JOIN temp_dx_creator c ON c.creator = t.creator
SET t.entered_by = c.entered_by;

-- provider: the encounter's first non-voided provider that has a non-voided name (lowest encounter_provider_id),
-- with that name's lowest person_name_id, as provider() picks them, found once
DROP TEMPORARY TABLE IF EXISTS temp_dx_provider_name;
CREATE TEMPORARY TABLE temp_dx_provider_name (provider_id int primary key, person_name_id int)
SELECT pv.provider_id, min(pn.person_name_id) AS person_name_id
FROM provider pv
INNER JOIN person_name pn ON pn.person_id = pv.person_id AND pn.voided = 0
GROUP BY pv.provider_id;

DROP TEMPORARY TABLE IF EXISTS temp_dx_first_provider;
CREATE TEMPORARY TABLE temp_dx_first_provider (encounter_id int primary key, encounter_provider_id int)
SELECT ep.encounter_id, min(ep.encounter_provider_id) AS encounter_provider_id
FROM encounter_provider ep
INNER JOIN temp_dx_encounter t ON t.encounter_id = ep.encounter_id
INNER JOIN temp_dx_provider_name n ON n.provider_id = ep.provider_id
WHERE ep.voided = 0
GROUP BY ep.encounter_id;

UPDATE temp_dx_encounter t
INNER JOIN temp_dx_first_provider f ON f.encounter_id = t.encounter_id
INNER JOIN encounter_provider ep ON ep.encounter_provider_id = f.encounter_provider_id
INNER JOIN temp_dx_provider_name n ON n.provider_id = ep.provider_id
INNER JOIN person_name pn ON pn.person_name_id = n.person_name_id
SET t.provider = concat(pn.given_name, ' ', pn.family_name);

UPDATE all_diagnosis d 
inner join temp_dx_encounter t on t.encounter_id = d.encounter_id
set d.encounter_location = t.encounter_location,
	d.age_at_encounter = t.age_at_encounter,
	d.entered_by = t.entered_by,
	d.provider = t.provider,
	d.date_created = t.date_created,
	d.retrospective = t.retrospective,
	d.visit_id = t.visit_id,
	d.encounter_type = t.encounter_type;

-- Diagnosis info
DROP TEMPORARY TABLE IF EXISTS temp_obs;
CREATE TEMPORARY TABLE temp_obs
SELECT
    o.obs_id,
    o.voided,
    o.obs_group_id,
    o.encounter_id,
    o.person_id,
    o.concept_id,
    o.value_coded,
    o.value_numeric,
    o.value_text,
    o.value_datetime,
    o.value_coded_name_id,
    o.comments
FROM obs o
JOIN all_diagnosis t ON t.obs_group_id = o.obs_group_id
WHERE o.voided = 0;

-- Indexes
CREATE INDEX temp_obs_concept_id ON temp_obs(concept_id);
CREATE INDEX temp_obs_ogi ON temp_obs(obs_group_id);
CREATE INDEX temp_obs_ci1 ON temp_obs(obs_group_id, concept_id);

set @dx_order = concept_from_mapping('PIH', '7537');
set @certainty = concept_from_mapping('PIH', '1379');

-- each question's latest answer in the group (highest obs_id), not the alphabetically last name
DROP TEMPORARY TABLE IF EXISTS temp_obs_latest;
CREATE TEMPORARY TABLE temp_obs_latest (obs_id int primary key)
select max(obs_id) as obs_id
from temp_obs
where concept_id in (@dx_order, @certainty)
group by obs_group_id, concept_id;

DROP TABLE IF EXISTS temp_obs_collated;
CREATE TEMPORARY TABLE temp_obs_collated AS
select obs_group_id,
max(case when concept_id = @dx_order then concept_name(value_coded,@locale) end) "dx_order",
max(case when concept_id = @certainty then concept_name(value_coded,@locale) end) "certainty"
from temp_obs o 
inner join temp_obs_latest l on l.obs_id = o.obs_id
group by obs_group_id;

create index temp_obs_collated_ogi on temp_obs_collated(obs_group_id);

update all_diagnosis d
inner join temp_obs_collated t on t.obs_group_id = d.obs_group_id
set d.dx_order = t.dx_order,
	d.certainty = t.certainty;

-- Diagnosis concept-level info
DROP TEMPORARY TABLE IF EXISTS temp_dx_concept;
CREATE TEMPORARY TABLE temp_dx_concept (
    diagnosis_concept   INT(11),
    icd10_code          VARCHAR(255),
    notifiable          INT(1),
    urgent              INT(1),
    womens_health       INT(1),
    psychological       INT(1),
    pediatric           INT(1),
    outpatient          INT(1),
    ncd                 INT(1),
    non_diagnosis       INT(1),
    ed                  INT(1),
    age_restricted      INT(1),
    oncology            INT(1)
);

INSERT INTO temp_dx_concept(diagnosis_concept)
SELECT DISTINCT diagnosis_concept FROM all_diagnosis;

CREATE INDEX temp_dx_patient_dc ON temp_dx_concept(diagnosis_concept);

-- ICD-10 code, as retrieveICD10(): the lowest ICD-10-WHO code mapped to the concept, preferring SAME-AS mappings,
-- found in one grouped pass (P6). The 1-character rank prefix makes min() order by rank, then code.
UPDATE temp_dx_concept t
INNER JOIN (SELECT crm.concept_id,
		substring(min(concat(if(cmt.uuid = '35543629-7d8c-11e1-909d-c80aa9edcf4e', '0', '1'), crt.code)), 2) AS code
	FROM concept_reference_term crt
	INNER JOIN concept_reference_map crm ON crm.concept_reference_term_id = crt.concept_reference_term_id
	INNER JOIN concept_reference_source crs ON crt.concept_source_id = crs.concept_source_id AND crs.retired = 0
	INNER JOIN concept_map_type cmt ON cmt.concept_map_type_id = crm.concept_map_type_id
	WHERE crt.retired = 0
	AND crs.name = 'ICD-10-WHO'
	GROUP BY crm.concept_id) i ON i.concept_id = t.diagnosis_concept
SET t.icd10_code = i.code;

-- Flags: the sets' concept ids in variables, not looked up in each row's SET (P7)
SELECT concept_id INTO @non_diagnoses
FROM concept
WHERE uuid = 'a2d2124b-fc2e-4aa2-ac87-792d4205dd8d';
set @notifiable_set = concept_from_mapping('PIH', '8612');
set @womens_health_set = concept_from_mapping('PIH', '7957');
set @urgent_set = concept_from_mapping('PIH', '7679');
set @psychological_set = concept_from_mapping('PIH', '7942');
set @pediatric_set = concept_from_mapping('PIH', '7933');
set @outpatient_set = concept_from_mapping('PIH', '7936');
set @ncd_set = concept_from_mapping('PIH', '7935');
set @ed_set = concept_from_mapping('PIH', '7934');
set @age_restricted_set = concept_from_mapping('PIH', '7677');
set @oncology_set = concept_from_mapping('PIH', '8934');

-- set membership, as concept_in_set(): 1 if the concept is in the set or in a set within it, otherwise null.
-- The sets' members (and their sets' members) are listed once, then joined (P6)
DROP TEMPORARY TABLE IF EXISTS temp_dx_set_member;
CREATE TEMPORARY TABLE temp_dx_set_member (concept_set int, concept_id int, primary key (concept_set, concept_id));
INSERT IGNORE INTO temp_dx_set_member (concept_set, concept_id)
SELECT cs.concept_set, cs.concept_id
FROM concept_set cs
WHERE cs.concept_set IN (@notifiable_set, @womens_health_set, @urgent_set, @psychological_set, @pediatric_set, @outpatient_set, @ncd_set, @non_diagnoses, @ed_set, @age_restricted_set, @oncology_set);
INSERT IGNORE INTO temp_dx_set_member (concept_set, concept_id)
SELECT cs.concept_set, cs2.concept_id
FROM concept_set cs
INNER JOIN concept_set cs2 ON cs2.concept_set = cs.concept_id
WHERE cs.concept_set IN (@notifiable_set, @womens_health_set, @urgent_set, @psychological_set, @pediatric_set, @outpatient_set, @ncd_set, @non_diagnoses, @ed_set, @age_restricted_set, @oncology_set);

UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @notifiable_set AND m.concept_id = t.diagnosis_concept SET t.notifiable = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @womens_health_set AND m.concept_id = t.diagnosis_concept SET t.womens_health = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @urgent_set AND m.concept_id = t.diagnosis_concept SET t.urgent = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @psychological_set AND m.concept_id = t.diagnosis_concept SET t.psychological = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @pediatric_set AND m.concept_id = t.diagnosis_concept SET t.pediatric = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @outpatient_set AND m.concept_id = t.diagnosis_concept SET t.outpatient = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @ncd_set AND m.concept_id = t.diagnosis_concept SET t.ncd = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @non_diagnoses AND m.concept_id = t.diagnosis_concept SET t.non_diagnosis = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @ed_set AND m.concept_id = t.diagnosis_concept SET t.ed = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @age_restricted_set AND m.concept_id = t.diagnosis_concept SET t.age_restricted = 1;
UPDATE temp_dx_concept t INNER JOIN temp_dx_set_member m ON m.concept_set = @oncology_set AND m.concept_id = t.diagnosis_concept SET t.oncology = 1;

update all_diagnosis d 
inner join temp_dx_concept t on t.diagnosis_concept = d.diagnosis_concept
set d.icd10_code = t.icd10_code,
d.notifiable = t.notifiable,
d.urgent = t.urgent,
d.womens_health = t.womens_health,
d.psychological = t.psychological,
d.pediatric = t.pediatric,
d.outpatient = t.outpatient,
d.ncd = t.ncd,
d.non_diagnosis = t.non_diagnosis,
d.ed = t.ed,
d.age_restricted = t.age_restricted,
d.oncology = t.oncology;

update all_diagnosis d
set diagnosis_entered = concept_name(diagnosis_concept, @locale),
	coded = 1
where d.diagnosis_concept is not null;

update all_diagnosis d
set diagnosis_coded_en = diagnosis_entered
where coded = 1;

update all_diagnosis d
set diagnosis_entered = value_text,
	coded = 0
where d.diagnosis_concept is null;

-- Final output
SELECT
    CONCAT(@partition, "-", d.patient_id) AS patient_id,
    d.patient_primary_id,
    d.loc_registered,
    d.unknown_patient,
    d.gender,
    d.age_at_encounter,
    d.district,
    d.chiefdom,
    CONCAT(@partition, "-", d.encounter_id) AS encounter_id,
    d.encounter_location,
    CONCAT(@partition, "-", d.obs_id) AS obs_id,    
    d.obs_datetime,
    d.entered_by,
    d.provider,
    d.diagnosis_entered,
    d.dx_order,
    d.certainty,
    d.coded,
    d.diagnosis_concept,
    d.diagnosis_coded_en,
    d.icd10_code,
    d.notifiable,
    d.urgent,
    d.womens_health,
    d.psychological,
    d.pediatric,
    d.outpatient,
    d.ncd,
    d.non_diagnosis,
    d.ed,
    d.age_restricted,
    d.oncology,
    d.date_created,
    -- entered more than 30 minutes after the obs datetime (full datetime, so later-day entries count)
    IF(TIMESTAMPDIFF(SECOND, d.obs_datetime, d.date_created) > 1800, 1, 0) AS retrospective,
    CONCAT(@partition, "-", d.visit_id) AS visit_id, 
    d.birthdate,
    d.birthdate_estimated,
    d.encounter_type,
    d.index_asc,
    d.index_desc
FROM all_diagnosis d;
