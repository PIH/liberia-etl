SET @partition = '${partitionNum}';
select encounter_type_id into @mh_consult from encounter_type et2 where uuid = 'a8584ab8-cc2a-11e5-9956-625662870761';
select encounter_type_id into @mh_intake from encounter_type et2 where uuid = 'fccd53c2-f802-439b-a7a2-2d680bd8b81b';
select encounter_type_id into @epilepsy_followup from encounter_type et2 where uuid = '74e06462-243e-4fad-8d7c-0bb3921322f1';
select encounter_type_id into @epilepsy_intake from encounter_type et2 where uuid = '7336a05e-4bd1-4e52-81c1-207697afc868';

drop temporary table if exists temp_mh_meds;
create temporary table temp_mh_meds
(
meds_id int auto_increment primary key,
patient_id int(11),
emr_id varchar(50),
encounter_id int(11),
encounter_type_id int(11),
creator int(11),
encounter_type varchar(255),
obs_group_id int(11),
encounter_date date,
provider varchar(50),
date_entered date,
user_entered varchar(50),
drug_short_name varchar(255),
drug_name varchar(255),
dose double,
dose_unit varchar(255),
dose_frequency varchar(50),
duration double,
duration_unit varchar(50),
route varchar(50),
additional_medication_comments varchar(255),
index_asc int(5),
index_desc int(5)
);

DROP TABLE IF EXISTS temp_encounter;
CREATE TEMPORARY TABLE temp_encounter AS
SELECT patient_id, encounter_id, encounter_datetime, creator, encounter_type, date_created
FROM encounter e
WHERE e.encounter_type in (@mh_consult, @mh_intake, @epilepsy_followup, @epilepsy_intake)
AND e.voided =0;

create index temp_encounter_ci1 on temp_encounter(encounter_id);

DROP TABLE IF EXISTS temp_obs;
CREATE TEMPORARY TABLE temp_obs AS
SELECT o.person_id, o.obs_id , o.obs_group_id , o.obs_datetime ,o.date_created , o.encounter_id, o.value_coded, o.value_drug, o.concept_id, o.value_numeric , o.value_datetime , o.value_text , o.voided
FROM temp_encounter te
INNER JOIN  obs o ON te.encounter_id=o.encounter_id
WHERE o.voided =0;

create index temp_obs_gc on temp_obs(obs_group_id, concept_id);
create index temp_obs_ec on temp_obs(encounter_id, concept_id);
create index temp_obs_oi on temp_obs(obs_id);

set @med_group = concept_from_mapping('PIH','10742');

-- encounter type name, date entered and creator taken from the joined rows, not looked up per row (P6, P7);
-- meds_id in a stated order (P1)
insert into temp_mh_meds(encounter_id, obs_group_id, patient_id, encounter_date, encounter_type_id, encounter_type, date_entered, creator)
select
e.encounter_id,
obs_id,
e.patient_id,
e.encounter_datetime,
e.encounter_type,
et.name,
e.date_created,
e.creator
from temp_obs o
inner join temp_encounter e on e.encounter_id  = o.encounter_id
left outer join encounter_type et on et.encounter_type_id = e.encounter_type
where o.concept_id = @med_group
order by o.obs_id;

create index temp_mh_meds_pi on temp_mh_meds(patient_id);
create index temp_mh_meds_ei on temp_mh_meds(encounter_id);
create index temp_mh_meds_ci on temp_mh_meds(creator);

set @identifier_type ='0bc545e0-f401-11e4-b939-0800200c9a66';

-- emr_id: each patient's preferred, latest non-voided identifier of the type, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6)
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @identifier_type);
drop temporary table if exists temp_mh_meds_emr_id;
create temporary table temp_mh_meds_emr_id (patient_id int primary key, emr_id varchar(50));
insert into temp_mh_meds_emr_id (patient_id)
select distinct patient_id from temp_mh_meds;

drop temporary table if exists temp_mh_meds_identifier;
create temporary table temp_mh_meds_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_mh_meds_emr_id p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_mh_meds_emr_id p
set p.emr_id =
	(select i.identifier from temp_mh_meds_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_mh_meds t
inner join temp_mh_meds_emr_id p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id;

-- user entered: the encounter creator's name, as encounter_creator(), looked up once per creator (P6)
drop temporary table if exists temp_mh_meds_creator;
create temporary table temp_mh_meds_creator (creator int, user_entered text, index (creator));
insert into temp_mh_meds_creator (creator)
select distinct creator from temp_mh_meds;
-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_mh_meds_creator_name;
create temporary table temp_mh_meds_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_mh_meds_creator);
update temp_mh_meds_creator c
set c.user_entered =
	(select n.user_name from temp_mh_meds_creator_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

update temp_mh_meds t
inner join temp_mh_meds_creator c on c.creator = t.creator
set t.user_entered = c.user_entered;

-- provider: the encounter's first non-voided provider that has a non-voided name (lowest encounter_provider_id),
-- with that name's lowest person_name_id, as provider() picks them, found once (P6)
drop temporary table if exists temp_mh_meds_provider_name;
create temporary table temp_mh_meds_provider_name (provider_id int primary key, person_name_id int)
select pv.provider_id, min(pn.person_name_id) as person_name_id
from provider pv
inner join person_name pn on pn.person_id = pv.person_id and pn.voided = 0
group by pv.provider_id;

drop temporary table if exists temp_mh_meds_first_provider;
create temporary table temp_mh_meds_first_provider (encounter_id int primary key, encounter_provider_id int)
select ep.encounter_id, min(ep.encounter_provider_id) as encounter_provider_id
from encounter_provider ep
inner join temp_encounter e on e.encounter_id = ep.encounter_id
inner join temp_mh_meds_provider_name n on n.provider_id = ep.provider_id
where ep.voided = 0
group by ep.encounter_id;

update temp_mh_meds t
inner join temp_mh_meds_first_provider f on f.encounter_id = t.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
inner join temp_mh_meds_provider_name n on n.provider_id = ep.provider_id
inner join person_name pn on pn.person_name_id = n.person_name_id
set t.provider = concat(pn.given_name, ' ', pn.family_name);

create index temp_mh_meds_gi on temp_mh_meds(obs_group_id);

-- the medication's answers, from the indexed temp_obs rather than obs, once per group (P6)
set @drug = concept_from_mapping('PIH','10634');
set @dose = concept_from_mapping('PIH','9073');
set @duration = concept_from_mapping('PIH','9075');
set @dose_frequency = concept_from_mapping('PIH','9363');
set @dose_unit = concept_from_mapping('PIH','10744');
set @duration_unit = concept_from_mapping('PIH','6412');
set @route = concept_from_mapping('PIH','12651');
set @comments = concept_from_mapping('PIH','10637');

-- coded answers grouped once, as obs_from_group_id_value_coded_list_from_temp() lists them (P6, P7)
update temp_mh_meds t
inner join (select obs_group_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @drug
	group by obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.drug_short_name = d.names;

update temp_mh_meds t
inner join (select o.obs_group_id,
		group_concat(distinct dr.name order by dr.name separator ' | ') as drug_names
	from temp_obs o
	left outer join drug dr on dr.drug_id = o.value_drug -- as drugName(), joined (P6)
	where o.concept_id = @drug
	group by o.obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.drug_name = d.drug_names;

update temp_mh_meds t
inner join (select obs_group_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @dose_frequency
	group by obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.dose_frequency = d.names;

update temp_mh_meds t
inner join (select obs_group_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @dose_unit
	group by obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.dose_unit = d.names;

-- dose and duration: the group's latest obs (by obs_datetime, then obs_id), as obs_from_group_id_value_numeric()
drop temporary table if exists temp_mh_meds_numeric;
create temporary table temp_mh_meds_numeric (obs_group_id int(11), dose_obs_id int(11), duration_obs_id int(11), index (obs_group_id));
insert into temp_mh_meds_numeric (obs_group_id)
select obs_group_id from temp_mh_meds;

-- (one temp_obs lookup per statement: a temporary table can't be opened twice in one)
update temp_mh_meds_numeric n
set n.dose_obs_id = (select o.obs_id from temp_obs o where o.obs_group_id = n.obs_group_id and o.concept_id = @dose
	order by o.obs_datetime desc, o.obs_id desc limit 1);

update temp_mh_meds_numeric n
set n.duration_obs_id = (select o.obs_id from temp_obs o where o.obs_group_id = n.obs_group_id and o.concept_id = @duration
	order by o.obs_datetime desc, o.obs_id desc limit 1);

update temp_mh_meds t
inner join temp_mh_meds_numeric n on n.obs_group_id = t.obs_group_id
inner join temp_obs o on o.obs_id = n.dose_obs_id
set t.dose = o.value_numeric;

update temp_mh_meds t
inner join temp_mh_meds_numeric n on n.obs_group_id = t.obs_group_id
inner join temp_obs o on o.obs_id = n.duration_obs_id
set t.duration = o.value_numeric;

update temp_mh_meds t
inner join (select obs_group_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @duration_unit
	group by obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.duration_unit = d.names;

update temp_mh_meds t
inner join (select obs_group_id,
		group_concat(distinct concept_name(value_coded, 'en') order by concept_name(value_coded, 'en') separator ' | ') as names
	from temp_obs
	where concept_id = @route
	group by obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.route = d.names;

update temp_mh_meds t
set additional_medication_comments =
	(select o.value_text from temp_obs o
	where o.encounter_id = t.encounter_id and o.concept_id = @comments
	order by o.date_created desc, o.obs_id desc limit 1);

-- index_asc / index_desc are calculated in the warehouse (derivations/update_index.sql)

select
    concat(@partition,"-",patient_id) patient_id,
    emr_id,
    concat(@partition,"-",encounter_id) encounter_id,
    encounter_type,
    concat(@partition,"-",obs_group_id) obs_group_id,
    encounter_date,
    provider,
    date_entered,
    user_entered,
    drug_short_name,
    drug_name,
    dose,
    dose_unit,
    dose_frequency,
    duration,
    duration_unit,
    route,
    additional_medication_comments,
    index_asc,
    index_desc
from temp_mh_meds;
