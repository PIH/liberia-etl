set @locale = 'en';
set @partition = '${partitionNum}';
set @program_id = program('Mental Health');
SELECT encounter_type_id INTO @mh_intake_enc FROM encounter_type WHERE uuid = 'fccd53c2-f802-439b-a7a2-2d680bd8b81b';
set @identifier_type ='0bc545e0-f401-11e4-b939-0800200c9a66';

DROP TABLE IF EXISTS temp_mh_patients;
create temporary table temp_mh_patients
(
enrollment_id int auto_increment primary key,
patient_id int,
program_id int,
encounter_id int,
emr_id varchar(255),
mh_mrn varchar(255),
dob date,
current_age int,
community varchar(255),
district varchar(255),
county varchar(255),
gender varchar(255),
referred_by varchar(255),
referred_from varchar(255),
date_enrolled date,
counseling_plan text,
outcome_date date,
program_outcome varchar(255),
mh_diagnoses text,
index_asc int,
index_desc int
);

INSERT INTO temp_mh_patients (patient_id, program_id, date_enrolled, outcome_date, program_outcome)
SELECT
    patient_id,
    program_id,
    date_enrolled,
    date_completed,
	concept_name(outcome_concept_id, 'en')
FROM patient_program
WHERE program_id = @program_id AND voided = 0
-- enrollment_id follows patient_program_id: the index numbering below breaks ties on it.
ORDER BY patient_program_id;

create index temp_mh_patients_pi on temp_mh_patients(patient_id);


set @mh_identifier = '23507d1e-4f22-11ea-9717-645d86728797'; -- mental health patient assign number

-- emr_id, mh_mrn and address: each patient's values found once from indexed copies, not looked up per enrollment (P6)
drop temporary table if exists temp_mh_patient_values;
create temporary table temp_mh_patient_values (patient_id int primary key, emr_id varchar(50), mh_mrn varchar(50), person_address_id int);
insert into temp_mh_patient_values (patient_id)
select distinct patient_id from temp_mh_patients;

-- identifiers: the preferred, latest non-voided one of each type, as patient_identifier() picks it
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @identifier_type);
set @mh_identifier_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @mh_identifier);
drop temporary table if exists temp_mh_patient_identifier;
create temporary table temp_mh_patient_identifier (index (patient_id, identifier_type, preferred, date_created, patient_identifier_id))
select i.patient_id, i.identifier_type, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_mh_patient_values p on p.patient_id = i.patient_id
where i.identifier_type in (@emr_id_type, @mh_identifier_type)
and i.voided = 0;

update temp_mh_patient_values p
set p.emr_id =
	(select i.identifier from temp_mh_patient_identifier i
	where i.patient_id = p.patient_id and i.identifier_type = @emr_id_type
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_mh_patient_values p
set p.mh_mrn =
	(select i.identifier from temp_mh_patient_identifier i
	where i.patient_id = p.patient_id and i.identifier_type = @mh_identifier_type
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

-- address: the preferred, latest non-voided one, as person_address_one() picks it
drop temporary table if exists temp_mh_patient_address;
create temporary table temp_mh_patient_address (index (person_id, preferred, date_created, person_address_id))
select a.person_id, a.preferred, a.date_created, a.person_address_id
from person_address a
inner join temp_mh_patient_values p on p.patient_id = a.person_id
where a.voided = 0;

update temp_mh_patient_values p
set p.person_address_id =
	(select a.person_address_id from temp_mh_patient_address a
	where a.person_id = p.patient_id
	order by a.preferred desc, a.date_created desc, a.person_address_id desc limit 1);

update temp_mh_patients t
inner join temp_mh_patient_values p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id,
	t.mh_mrn = p.mh_mrn;

update temp_mh_patients t
inner join temp_mh_patient_values p on p.patient_id = t.patient_id
inner join person_address a on a.person_address_id = p.person_address_id
set t.community = a.address1,
	t.district = a.city_village,
	t.county = a.state_province;

-- age, gender (non-voided person, as gender()) and birthdate, joined rather than looked up per enrollment (P6)
UPDATE temp_mh_patients t
INNER JOIN person p ON p.person_id = t.patient_id
SET t.current_age = TIMESTAMPDIFF(YEAR, p.birthdate, now()),
	t.gender = if(p.voided = 0, p.gender, null),
	t.dob = p.birthdate;


DROP TABLE IF EXISTS temp_encounter;
CREATE TEMPORARY TABLE temp_encounter AS
SELECT patient_id, encounter_id, encounter_datetime, encounter_type
FROM encounter e
WHERE e.encounter_type = @mh_intake_enc
AND e.voided =0;

CREATE INDEX t_enc_patient_id ON temp_encounter (patient_id);

DROP TABLE IF EXISTS temp_obs;
CREATE TEMPORARY TABLE temp_obs AS
SELECT o.person_id, o.obs_id , o.obs_group_id , o.obs_datetime ,o.date_created , o.encounter_id, o.value_coded, o.concept_id, o.value_numeric , o.value_datetime , o.value_text , o.voided
FROM temp_encounter te  INNER JOIN  obs o ON te.encounter_id=o.encounter_id
WHERE o.voided =0;

create index temp_obs_pc on temp_obs(person_id, concept_id);

-- index_asc / index_desc = 1 + the number of the patient's enrollments that come before it by date_enrolled
-- (a missing date first in ascending order), then enrollment_id; counted against a copy
-- (a temporary table can't be opened twice in one statement)
drop temporary table if exists temp_mh_patients_index_order;
CREATE TEMPORARY TABLE temp_mh_patients_index_order (index (patient_id, date_enrolled, enrollment_id))
SELECT patient_id, date_enrolled, enrollment_id FROM temp_mh_patients;

update temp_mh_patients tmhp
set tmhp.index_asc =
    (select count(*) from temp_mh_patients_index_order c
     where c.patient_id = tmhp.patient_id
       and (ifnull(c.date_enrolled, '1000-01-01') < ifnull(tmhp.date_enrolled, '1000-01-01')
            or (ifnull(c.date_enrolled, '1000-01-01') = ifnull(tmhp.date_enrolled, '1000-01-01')
                and c.enrollment_id < tmhp.enrollment_id))) + 1;

update temp_mh_patients tmhp
set tmhp.index_desc =
    (select count(*) from temp_mh_patients_index_order c
     where c.patient_id = tmhp.patient_id
       and (ifnull(c.date_enrolled, '1000-01-01') > ifnull(tmhp.date_enrolled, '1000-01-01')
            or (ifnull(c.date_enrolled, '1000-01-01') = ifnull(tmhp.date_enrolled, '1000-01-01')
                and c.enrollment_id > tmhp.enrollment_id))) + 1;

set @referred_by =  CONCEPT_FROM_MAPPING('PIH', '10647');
set @referred_from = CONCEPT_FROM_MAPPING('PIH', '1272');
set @counseling_plan = CONCEPT_FROM_MAPPING('PIH', '14479');

-- the patient's latest answer (highest obs_id) across their intake encounters, so each UPDATE matches one row (P10)
DROP TEMPORARY TABLE IF EXISTS temp_obs_latest;
CREATE TEMPORARY TABLE temp_obs_latest (person_id int, concept_id int, obs_id int, index (person_id, concept_id), index (obs_id))
SELECT person_id, concept_id, max(obs_id) AS obs_id
FROM temp_obs
WHERE concept_id in (@referred_by, @referred_from, @counseling_plan)
GROUP BY person_id, concept_id;

create index temp_obs_oi on temp_obs(obs_id);

UPDATE temp_mh_patients tmh
INNER JOIN temp_obs_latest l ON l.person_id = tmh.patient_id AND l.concept_id = @referred_by
INNER JOIN temp_obs o ON o.obs_id = l.obs_id
SET tmh.referred_by = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_patients tmh
INNER JOIN temp_obs_latest l ON l.person_id = tmh.patient_id AND l.concept_id = @referred_from
INNER JOIN temp_obs o ON o.obs_id = l.obs_id
SET tmh.referred_from = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_patients tmh
INNER JOIN temp_obs_latest l ON l.person_id = tmh.patient_id AND l.concept_id = @counseling_plan
INNER JOIN temp_obs o ON o.obs_id = l.obs_id
SET tmh.counseling_plan = o.value_text;

set @mh_diagnoses = concept_from_mapping('PIH','7942');
DROP temporary table IF EXISTS temp_mh_dx_set;
create temporary table temp_mh_dx_set
select concept_id from concept_set
where concept_set  = @mh_diagnoses;

insert into temp_mh_dx_set  -- in case there are any sets of diagnoses within this set
select concept_id from concept_set
where concept_set in
  (select concept_id from concept_set
where concept_set  = @mh_diagnoses);

set @diagnosis = concept_from_mapping('PIH','3064');
update temp_mh_patients t
inner join
 (select o.person_id, group_concat(distinct concept_name(o.value_coded, @locale) order by concept_name(o.value_coded, @locale)) dxs
from obs o
inner join temp_mh_dx_set s on s.concept_id = o.value_coded
where o.concept_id =@diagnosis and o.voided = 0
group by o.person_id) i on i.person_id = t.patient_id
set t.mh_diagnoses = i.dxs ;

SELECT
    concat(@partition,"-",patient_id) patient_id,
    emr_id,
    mh_mrn,
    dob,
    gender,
    community,
    district,
    county,
    current_age,
    referred_by,
    referred_from,
    date_enrolled,
    outcome_date,
    counseling_plan,
    mh_diagnoses,
    program_outcome,
    index_asc,
    index_desc
FROM
    temp_mh_patients;
