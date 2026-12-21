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
SELECT patient_id, encounter_id, encounter_datetime, creator, encounter_type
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

insert into temp_mh_meds(encounter_id, obs_group_id, patient_id, encounter_date, encounter_type_id)
select
e.encounter_id,
obs_id,
e.patient_id,
e.encounter_datetime,
e.encounter_type
from temp_obs o
inner join temp_encounter e on e.encounter_id  = o.encounter_id
where concept_id = concept_from_mapping('PIH','10742')
order by o.obs_id;

set @identifier_type ='0bc545e0-f401-11e4-b939-0800200c9a66';

update temp_mh_meds t
set emr_id = patient_identifier(t.patient_id, @identifier_type);

update temp_mh_meds t
set encounter_type = encounter_type_name_from_id(t.encounter_type_id);

update temp_mh_meds t
set user_entered = encounter_creator(t.encounter_id);

update temp_mh_meds t
set provider = provider(t.encounter_id);

update temp_mh_meds t
set date_entered = encounter_date_created(t.encounter_id);

create index temp_mh_meds_gi on temp_mh_meds(obs_group_id);

-- the medication's answers, from the indexed temp_obs rather than obs, once per group (P6)
set @drug = concept_from_mapping('PIH','10634');
set @dose = concept_from_mapping('PIH','9073');
set @duration = concept_from_mapping('PIH','9075');

update temp_mh_meds t
set drug_short_name = obs_from_group_id_value_coded_list_from_temp(t.obs_group_id, 'PIH','10634','en');

update temp_mh_meds t
inner join (select obs_group_id,
		group_concat(distinct drugName(value_drug) order by drugName(value_drug) separator ' | ') as drug_names
	from temp_obs
	where concept_id = @drug
	group by obs_group_id) d on d.obs_group_id = t.obs_group_id
set t.drug_name = d.drug_names;

update temp_mh_meds t
set dose_frequency = obs_from_group_id_value_coded_list_from_temp(t.obs_group_id, 'PIH','9363','en');

update temp_mh_meds t
set dose_unit = obs_from_group_id_value_coded_list_from_temp(t.obs_group_id, 'PIH','10744','en');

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
set duration_unit = obs_from_group_id_value_coded_list_from_temp(t.obs_group_id, 'PIH','6412', 'en');

update temp_mh_meds t
set route = obs_from_group_id_value_coded_list_from_temp(t.obs_group_id, 'PIH','12651','en');

update temp_mh_meds t
set additional_medication_comments = obs_value_text_from_temp(t.encounter_id, 'PIH','10637');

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
