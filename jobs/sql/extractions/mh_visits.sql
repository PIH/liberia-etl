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
    return_visit_date date,
    creator int
);

DROP TABLE IF EXISTS temp_encounter;
CREATE TEMPORARY TABLE temp_encounter AS
SELECT patient_id, encounter_id, encounter_datetime, creator, encounter_type, date_created
FROM encounter e
WHERE e.encounter_type in (@mh_consult, @mh_intake)
AND e.voided =0;

-- encounter type name joined rather than looked up per row (P6); visits_id in a stated order (P1)
insert into temp_mh_visits (patient_id, encounter_type, encounter_id, encounter_date, date_entered, creator)
select
e.patient_id,
et.name,
e.encounter_id,
e.encounter_datetime,
e.date_created,
e.creator
from temp_encounter e
left outer join encounter_type et on et.encounter_type_id = e.encounter_type
order by e.encounter_id;

create index temp_mh_visits_ei on temp_mh_visits(encounter_id);
create index temp_encounter_ci1 on temp_encounter(encounter_id);
create index temp_mh_visits_pi on temp_mh_visits(patient_id);
create index temp_mh_visits_ci on temp_mh_visits(creator);

-- emr_id: each patient's preferred, latest non-voided identifier of the type, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6)
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @identifier_type);
drop temporary table if exists temp_mh_visits_emr_id;
create temporary table temp_mh_visits_emr_id (patient_id int primary key, emr_id varchar(50));
insert into temp_mh_visits_emr_id (patient_id)
select distinct patient_id from temp_mh_visits;

drop temporary table if exists temp_mh_visits_identifier;
create temporary table temp_mh_visits_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_mh_visits_emr_id p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_mh_visits_emr_id p
set p.emr_id =
	(select i.identifier from temp_mh_visits_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_mh_visits t
inner join temp_mh_visits_emr_id p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id;

-- provider: the encounter's first non-voided provider that has a non-voided name (lowest encounter_provider_id),
-- with that name's lowest person_name_id, as provider() picks them, found once (P6)
drop temporary table if exists temp_mh_visits_provider_name;
create temporary table temp_mh_visits_provider_name (provider_id int primary key, person_name_id int)
select pv.provider_id, min(pn.person_name_id) as person_name_id
from provider pv
inner join person_name pn on pn.person_id = pv.person_id and pn.voided = 0
group by pv.provider_id;

drop temporary table if exists temp_mh_visits_first_provider;
create temporary table temp_mh_visits_first_provider (encounter_id int primary key, encounter_provider_id int)
select ep.encounter_id, min(ep.encounter_provider_id) as encounter_provider_id
from encounter_provider ep
inner join temp_encounter e on e.encounter_id = ep.encounter_id
inner join temp_mh_visits_provider_name n on n.provider_id = ep.provider_id
where ep.voided = 0
group by ep.encounter_id;

update temp_mh_visits t
inner join temp_mh_visits_first_provider f on f.encounter_id = t.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
inner join temp_mh_visits_provider_name n on n.provider_id = ep.provider_id
inner join person_name pn on pn.person_name_id = n.person_name_id
set t.provider = concat(pn.given_name, ' ', pn.family_name);

-- user entered: the encounter creator's name, as encounter_creator(), looked up once per creator (P6)
drop temporary table if exists temp_mh_visits_creator;
create temporary table temp_mh_visits_creator (creator int, user_entered text, index (creator));
insert into temp_mh_visits_creator (creator)
select distinct creator from temp_mh_visits;
-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_mh_visits_creator_name;
create temporary table temp_mh_visits_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_mh_visits_creator);
update temp_mh_visits_creator c
set c.user_entered =
	(select n.user_name from temp_mh_visits_creator_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

update temp_mh_visits t
inner join temp_mh_visits_creator c on c.creator = t.creator
set t.user_entered = c.user_entered;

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

-- lookups in variables, not calls in the statements (P7)
set @illicit_drugs = concept_from_mapping('PIH', '2546');
set @alcohol_use = concept_from_mapping('PIH', '1552');
set @tobacco = concept_from_mapping('PIH', '2545');
set @tsq = concept_from_mapping('PIH', '14668');
set @gad_7 = concept_from_mapping('PIH', '11733');
set @phq_9 = concept_from_mapping('PIH', '11586');
set @cage = concept_from_mapping('PIH', '14641');
set @cgi = concept_from_mapping('PIH', '14670');
set @suicidal_ideation = concept_from_mapping('PIH', '10633');
set @homicidal_ideation = concept_from_mapping('PIH', '14108');
set @cf_concentration = concept_from_mapping('PIH', '14271');
set @whodas = concept_from_mapping('PIH', '10589');
set @cf_memory = concept_from_mapping('PIH', '14272');
set @cf_judgement = concept_from_mapping('PIH', '14110');
set @cf_insight = concept_from_mapping('PIH', '14109');
set @suicidality_screening = concept_from_mapping('PIH', '10648');
set @suicide_risk_result = concept_from_mapping('PIH', '12376');
set @counselling_plan = concept_from_mapping('PIH', '14479');
set @ms_mood = concept_from_mapping('PIH', '14131');
set @ms_appearance_posture = concept_from_mapping('PIH', '14126');
set @ms_speech = concept_from_mapping('PIH', '14286');
set @ms_affect = concept_from_mapping('PIH', '14155');
set @ms_thought_process = concept_from_mapping('PIH', '14156');
set @ms_thought_perceptual_content = concept_from_mapping('PIH', '14259');
set @cf_consciousness_orient = concept_from_mapping('PIH', '14107');
set @return_visit_date = concept_from_mapping('PIH', '5096');
set @yes = concept_from_mapping('PIH', 'YES');
set @no = concept_from_mapping('PIH', 'NO');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @illicit_drugs
SET tmhv.illicit_drugs_use = CONCEPT_NAME(value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @alcohol_use
SET tmhv.alcohol_use = CONCEPT_NAME(value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @tobacco
SET tmhv.tobacco = CONCEPT_NAME(value_coded, 'en');

-- each question's latest answer (date_created, then obs_id), as the obs_value_*_from_temp functions pick it,
-- read from the indexed temp_obs; coded lists grouped once, as obs_value_coded_list_from_temp lists them (P6)
UPDATE temp_mh_visits tmhv
SET tmhv.tsq_score =
	(select o.value_numeric from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @tsq
	order by o.date_created desc, o.obs_id desc limit 1);

UPDATE temp_mh_visits tmhv
SET tmhv.gad_7_score =
	(select o.value_numeric from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @gad_7
	order by o.date_created desc, o.obs_id desc limit 1);

UPDATE temp_mh_visits tmhv
SET tmhv.phq_9_score =
	(select o.value_numeric from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @phq_9
	order by o.date_created desc, o.obs_id desc limit 1);

UPDATE temp_mh_visits tmhv
SET tmhv.cage_score =
	(select o.value_numeric from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @cage
	order by o.date_created desc, o.obs_id desc limit 1);

UPDATE temp_mh_visits tmhv
SET tmhv.cgi =
	(select o.value_numeric from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @cgi
	order by o.date_created desc, o.obs_id desc limit 1);

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @suicidal_ideation
SET tmhv.suicidal_ideation = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @homicidal_ideation
SET tmhv.homicidal_ideation = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_concentration
SET tmhv.cf_concentration = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @whodas
SET tmhv.whodas_score = o.value_numeric;

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_memory
SET tmhv.cf_memory = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_judgement
SET tmhv.cf_judgement = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @cf_insight
SET tmhv.cf_insight = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @suicidality_screening
-- as value_coded_as_boolean(), from the row already joined rather than obs (P6)
SET tmhv.suicidality_screening = case o.value_coded when @yes then 1 when @no then 0 end;

UPDATE temp_mh_visits tmhv
INNER JOIN temp_obs o ON tmhv.encounter_id = o.encounter_id
INNER JOIN temp_obs_latest l ON l.obs_id = o.obs_id
AND o.concept_id = @suicide_risk_result
SET tmhv.result_of_suicide_risk_evaluation = CONCEPT_NAME(o.value_coded, 'en');

UPDATE temp_mh_visits tmhv
SET tmhv.counselling_plan =
	(select o.value_text from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @counselling_plan
	order by o.date_created desc, o.obs_id desc limit 1);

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
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @ms_mood
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.ms_mood = l.names;

update temp_mh_visits tmhv
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @ms_appearance_posture
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.ms_appearance_posture = l.names;

update temp_mh_visits tmhv
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @ms_speech
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.ms_speech = l.names;

update temp_mh_visits tmhv
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @ms_affect
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.ms_affect = l.names;

update temp_mh_visits tmhv
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @ms_thought_process
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.ms_thought_process = l.names;

update temp_mh_visits tmhv
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @ms_thought_perceptual_content
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.ms_thought_perceptual_content = l.names;

update temp_mh_visits tmhv
inner join (select encounter_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @cf_consciousness_orient
	group by encounter_id) l on l.encounter_id = tmhv.encounter_id
set tmhv.cf_consciousness_orient = l.names;

UPDATE temp_mh_visits tmhv SET tmhv.return_visit_date=
	(select o.value_datetime from temp_obs o
	where o.encounter_id = tmhv.encounter_id and o.concept_id = @return_visit_date
	order by o.date_created desc, o.obs_id desc limit 1);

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
