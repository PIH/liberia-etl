set @partition = '${partitionNum}';
select encounter_type_id into @mh_consult from encounter_type et2 where uuid = 'a8584ab8-cc2a-11e5-9956-625662870761';
select encounter_type_id into @mh_intake from encounter_type et2 where uuid = 'fccd53c2-f802-439b-a7a2-2d680bd8b81b';
set @identifier_type ='0bc545e0-f401-11e4-b939-0800200c9a66';

drop temporary table if exists temp_mh_visits;
create temporary table temp_mh_visits (
	visits_id int auto_increment primary key,
	patient_id int,
    emr_id varchar(255),
    encounter_id int,
    encounter_date datetime,
    encounter_type varchar(255),
    provider varchar(255),
    suicidal_ideation text,
    homicidal_ideation text,
    suicidality_screening int(255),
    result_of_suicide_risk_evaluation varchar(255),
    ms_appearance_posture varchar(255),
    ms_speech varchar(255),
    ms_mood varchar(255),
    ms_affect varchar(255),
    ms_thought_process varchar(255),
    ms_thought_perceptual_content varchar(255),
    cf_consciousness_orient varchar(255),
    cf_concentration varchar(255),
    cf_memory varchar(255),
    cf_judgement varchar(255),
    cf_insight varchar(255),
    alcohol_use varchar(255),
    illicit_drugs_use varchar(255),
    tobacco varchar(255),
    tsq_score double,
    gad_7_score double,
    phq_9_score double,
    cage_score double,
    cgi double,
    whodas_score int,
    date_entered datetime,
    user_entered varchar(255),
    counselling_plan text,
    index_asc int,
    index_desc int,
    return_visit_date date
);

DROP TABLE IF EXISTS temp_encounter;
CREATE TEMPORARY TABLE temp_encounter AS
SELECT patient_id, encounter_id, encounter_datetime, creator, encounter_type
FROM encounter e
WHERE e.encounter_type in (@mh_consult, @mh_intake)
AND e.voided =0;

insert into temp_mh_visits (patient_id, emr_id, encounter_type, encounter_id, encounter_date)
select
e.patient_id,
patient_identifier(patient_id, @identifier_type),
encounter_type_name_from_id(e.encounter_type),
e.encounter_id,
e.encounter_datetime
from temp_encounter e
order by e.encounter_id;

create index temp_mh_visits_ei on temp_mh_visits(encounter_id);
create index temp_encounter_ci1 on temp_encounter(encounter_id);

DROP TABLE IF EXISTS temp_obs;
CREATE TEMPORARY TABLE temp_obs AS
SELECT o.encounter_id, o.obs_id , o.obs_group_id , o.obs_datetime ,o.date_created , o.person_id, o.value_coded, o.concept_id, o.value_numeric , o.value_datetime , o.value_text , o.voided
FROM temp_encounter te
INNER JOIN  obs o ON te.encounter_id=o.encounter_id
WHERE o.voided =0;

create index temp_obs_ci on temp_obs(concept_id);
create index temp_obs_ci_ei on temp_obs(encounter_id,concept_id);

-- each question's latest obs in the encounter (highest obs_id), so the UPDATE joins below match one row (P10)
DROP TEMPORARY TABLE IF EXISTS temp_obs_latest;
create temporary table temp_obs_latest (obs_id int primary key)
select max(obs_id) as obs_id from temp_obs group by encounter_id, concept_id;

update temp_mh_visits tmhv set emr_id = patient_identifier(patient_id, @identifier_type);

set @illicit_drugs_use = CONCEPT_FROM_MAPPING('PIH', '2546');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @illicit_drugs_use
SET tmhv.illicit_drugs_use = CONCEPT_NAME(value_coded, 'en');

set @alcohol_use = CONCEPT_FROM_MAPPING('PIH', '1552');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @alcohol_use
SET tmhv.alcohol_use = CONCEPT_NAME(value_coded, 'en');

set @tobacco = CONCEPT_FROM_MAPPING('PIH', '2545');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @tobacco
SET tmhv.tobacco = CONCEPT_NAME(value_coded, 'en');

UPDATE temp_mh_visits tmhv
SET tmhv.tsq_score = obs_value_numeric_from_temp(encounter_id,'PIH', '14668');

UPDATE temp_mh_visits tmhv
SET tmhv.gad_7_score = obs_value_numeric_from_temp(encounter_id,'PIH', '11733');

UPDATE temp_mh_visits tmhv
SET tmhv.phq_9_score = obs_value_numeric_from_temp(encounter_id,'PIH', '11586');

UPDATE temp_mh_visits tmhv
SET tmhv.cage_score = obs_value_numeric_from_temp(encounter_id,'PIH', '14641');

UPDATE temp_mh_visits tmhv
SET tmhv.cgi = obs_value_numeric_from_temp(encounter_id,'PIH', '14670');

set @suicidal_ideation = CONCEPT_FROM_MAPPING('PIH', '10633');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @suicidal_ideation
SET tmhv.suicidal_ideation = CONCEPT_NAME(o.value_coded, 'en');

set @homicidal_ideation = CONCEPT_FROM_MAPPING('PIH', '14108');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @homicidal_ideation
SET tmhv.homicidal_ideation = CONCEPT_NAME(o.value_coded, 'en');

update temp_mh_visits set provider = provider(encounter_id);
update temp_mh_visits set user_entered = encounter_creator(encounter_id);

set @cf_concentration = CONCEPT_FROM_MAPPING('PIH', '14271');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_concentration
SET tmhv.cf_concentration = CONCEPT_NAME(o.value_coded, 'en');

set @whodas_score = CONCEPT_FROM_MAPPING('PIH', '10589');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @whodas_score
SET tmhv.whodas_score = o.value_numeric;

set @cf_memory = CONCEPT_FROM_MAPPING('PIH', '14272');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_memory
SET tmhv.cf_memory = CONCEPT_NAME(o.value_coded, 'en');

set @cf_judgement = CONCEPT_FROM_MAPPING('PIH', '14110');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_judgement
SET tmhv.cf_judgement = CONCEPT_NAME(o.value_coded, 'en');

set @cf_insight = CONCEPT_FROM_MAPPING('PIH', '14109');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_insight
SET tmhv.cf_insight = CONCEPT_NAME(o.value_coded, 'en');

set @suicidality_screening = CONCEPT_FROM_MAPPING('PIH', '10648');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @suicidality_screening
SET tmhv.suicidality_screening = value_coded_as_boolean(o.obs_id);

set @result_of_suicide_risk_evaluation = CONCEPT_FROM_MAPPING('PIH', '12376');
UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @result_of_suicide_risk_evaluation
SET tmhv.result_of_suicide_risk_evaluation = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
SET tmhv.counselling_plan = obs_value_text_from_temp(encounter_id, 'PIH', '14479');

-- index_asc / index_desc = 1 + the number of the patient's visits that come before it in that order,
-- counted against a copy (a temporary table can't be opened twice in one statement)
drop temporary table if exists temp_mh_visits_index_order;
CREATE TEMPORARY TABLE temp_mh_visits_index_order (index (patient_id, encounter_date, encounter_id))
SELECT patient_id, encounter_date, encounter_id FROM temp_mh_visits;

update temp_mh_visits tmhv
set tmhv.index_asc =
    (select count(*) from temp_mh_visits_index_order c
     where c.patient_id = tmhv.patient_id
       and (c.encounter_date < tmhv.encounter_date
            or (c.encounter_date = tmhv.encounter_date and c.encounter_id < tmhv.encounter_id))) + 1;

update temp_mh_visits tmhv
set tmhv.index_desc =
    (select count(*) from temp_mh_visits_index_order c
     where c.patient_id = tmhv.patient_id
       and (c.encounter_date > tmhv.encounter_date
            or (c.encounter_date = tmhv.encounter_date and c.encounter_id > tmhv.encounter_id))) + 1;

update temp_mh_visits tmhv
set tmhv.ms_mood = obs_value_coded_list_from_temp(encounter_id, 'PIH','14131','en');

update temp_mh_visits tmhv
set tmhv.ms_appearance_posture = obs_value_coded_list_from_temp(encounter_id, 'PIH','14126','en');

update temp_mh_visits tmhv
set tmhv.ms_speech = obs_value_coded_list_from_temp(encounter_id,'PIH','14286', 'en');

update temp_mh_visits tmhv
set tmhv.ms_affect = obs_value_coded_list_from_temp(encounter_id, 'PIH','14155','en');

update temp_mh_visits tmhv
set tmhv.ms_thought_process = obs_value_coded_list_from_temp(encounter_id, 'PIH','14156','en');

update temp_mh_visits tmhv
set tmhv.ms_thought_perceptual_content = obs_value_coded_list_from_temp(encounter_id, 'PIH','14259','en');

update temp_mh_visits tmhv
set tmhv.cf_consciousness_orient = obs_value_coded_list_from_temp(encounter_id, 'PIH','14107','en');

update temp_mh_visits tmhv
set tmhv.date_entered = encounter_date_created(encounter_id);

UPDATE temp_mh_visits tmhv SET tmhv.return_visit_date=obs_value_datetime_from_temp(encounter_id, 'PIH','5096');

select
    concat(@partition,"-",patient_id) patient_id,
    emr_id,
    concat(@partition,"-",encounter_id) encounter_id,
    encounter_date,
    encounter_type,
    provider,
    suicidal_ideation,
    homicidal_ideation,
    suicidality_screening,
    result_of_suicide_risk_evaluation,
    ms_appearance_posture,
    ms_speech,
    ms_mood,
    ms_affect,
    ms_thought_process,
    ms_thought_perceptual_content,
    cf_consciousness_orient,
    cf_concentration,
    cf_memory,
    cf_judgement,
    cf_insight,
    alcohol_use,
    illicit_drugs_use,
    tobacco,
    tsq_score,
    gad_7_score,
    phq_9_score,
    cage_score,
    cgi,
    whodas_score,
    date_entered,
    user_entered,
    counselling_plan,
    index_asc,
    index_desc,
    return_visit_date
from temp_mh_visits;
