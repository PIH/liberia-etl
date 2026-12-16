SET @locale = global_property_value('default_locale', 'en');
SET @partition = '${partitionNum}';
set sql_safe_updates = 0;

drop temporary table if exists temp_diagnoses;
create temporary table temp_diagnoses (
    obs_id                  int not null,
    obs_group_id            int,
    patient_id              int,
    encounter_id            int,
    encounter_datetime      datetime,
    date_entered            datetime,
    user_created_id         int,
    diagnosis_concept_id    int,
    emr_id                  varchar(50),
    encounter_type          varchar(255),
    encounter_location      varchar(255),
    user_entered            varchar(255),
    encounter_provider      varchar(255),
    diagnosis_order         varchar(50),
    diagnosis               varchar(255)
);
create index temp_diagnoses_group_idx on temp_diagnoses(obs_group_id);
create index temp_diagnoses_patient_idx on temp_diagnoses(patient_id);
create index temp_diagnoses_encounter_idx on temp_diagnoses(encounter_id);
create index temp_diagnoses_user_created_idx on temp_diagnoses(user_created_id);

set @mentalHealthDiagnosisSet = concept_from_mapping('PIH', 'HUM Psychological diagnosis');
set @diagnosisConcept = concept_from_mapping('PIH', 'DIAGNOSIS');

-- encounter type and location names joined, not looked up per row (as encounter_type_name(), which skips
-- retired types, and encounter_location_name()) (P6)
insert into temp_diagnoses (obs_id, obs_group_id, patient_id, encounter_id, encounter_datetime, date_entered, user_created_id, diagnosis_concept_id,
	encounter_type, encounter_location)
select o.obs_id, o.obs_group_id, o.person_id, o.encounter_id, e.encounter_datetime, e.date_created, o.creator, o.value_coded,
	et.name, l.name
from obs o
inner join encounter e on o.encounter_id = e.encounter_id
inner join patient p on e.patient_id = p.patient_id
left outer join encounter_type et on et.encounter_type_id = e.encounter_type and et.retired = 0
left outer join location l on l.location_id = e.location_id
where o.voided = 0 and e.voided = 0 and p.voided = 0
and o.concept_id = @diagnosisConcept
and o.value_coded in (select concept_id from concept_set where concept_set = @mentalHealthDiagnosisSet);

-- emr_id: each patient's preferred, latest non-voided primary identifier, as primary_emr_id() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6, P7)
set @primary_emr_id_uuid = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id_uuid);
drop temporary table if exists temp_mh_dx_emr_id;
create temporary table temp_mh_dx_emr_id (patient_id int primary key, emr_id varchar(50));
insert into temp_mh_dx_emr_id (patient_id)
select distinct patient_id from temp_diagnoses;

drop temporary table if exists temp_mh_dx_identifier;
create temporary table temp_mh_dx_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_mh_dx_emr_id p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_mh_dx_emr_id p
set p.emr_id =
	(select i.identifier from temp_mh_dx_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_diagnoses t
inner join temp_mh_dx_emr_id p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id;

-- user entered: the obs creator's name, looked up once per user (P6)
drop temporary table if exists temp_mh_dx_creator;
create temporary table temp_mh_dx_creator (user_id int, user_entered text, index (user_id));
insert into temp_mh_dx_creator (user_id)
select distinct user_created_id from temp_diagnoses;
-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_mh_dx_creator_name;
create temporary table temp_mh_dx_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select user_id from temp_mh_dx_creator);
update temp_mh_dx_creator c
set c.user_entered =
	(select n.user_name from temp_mh_dx_creator_name n
	where n.user_id = c.user_id
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

update temp_diagnoses t
inner join temp_mh_dx_creator c on c.user_id = t.user_created_id
set t.user_entered = c.user_entered;

-- provider: the encounter's first non-voided provider that has a non-voided name (lowest encounter_provider_id),
-- with that name's lowest person_name_id, as provider() picks them, found once (P6)
drop temporary table if exists temp_mh_dx_provider_name;
create temporary table temp_mh_dx_provider_name (provider_id int primary key, person_name_id int)
select pv.provider_id, min(pn.person_name_id) as person_name_id
from provider pv
inner join person_name pn on pn.person_id = pv.person_id and pn.voided = 0
group by pv.provider_id;

drop temporary table if exists temp_mh_dx_encounter;
create temporary table temp_mh_dx_encounter (encounter_id int primary key)
select distinct encounter_id from temp_diagnoses;

drop temporary table if exists temp_mh_dx_first_provider;
create temporary table temp_mh_dx_first_provider (encounter_id int primary key, encounter_provider_id int)
select ep.encounter_id, min(ep.encounter_provider_id) as encounter_provider_id
from encounter_provider ep
inner join temp_mh_dx_encounter e on e.encounter_id = ep.encounter_id
inner join temp_mh_dx_provider_name n on n.provider_id = ep.provider_id
where ep.voided = 0
group by ep.encounter_id;

update temp_diagnoses t
inner join temp_mh_dx_first_provider f on f.encounter_id = t.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
inner join temp_mh_dx_provider_name n on n.provider_id = ep.provider_id
inner join person_name pn on pn.person_name_id = n.person_name_id
set t.encounter_provider = concat(pn.given_name, ' ', pn.family_name);

-- diagnosis order: the group's latest (date_created, then obs_id) non-voided answer, as obs_from_group_id_value_coded()
-- picks it. The groups' answers are copied once, then picked per group from the indexed copy (P6, P7)
set @dx_order = concept_from_mapping('PIH', 'Diagnosis order');
drop temporary table if exists temp_mh_dx_order_obs;
create temporary table temp_mh_dx_order_obs (index (obs_group_id, date_created, obs_id))
select o.obs_group_id, o.date_created, o.obs_id, o.value_coded
from obs o
where o.voided = 0
and o.concept_id = @dx_order
and o.obs_group_id in (select obs_group_id from temp_diagnoses);

drop temporary table if exists temp_mh_dx_order;
create temporary table temp_mh_dx_order (obs_group_id int primary key, value_coded int)
select distinct obs_group_id from temp_diagnoses where obs_group_id is not null;

update temp_mh_dx_order d
set d.value_coded =
	(select o.value_coded from temp_mh_dx_order_obs o
	where o.obs_group_id = d.obs_group_id
	order by o.date_created desc, o.obs_id desc limit 1);

update temp_diagnoses t
inner join temp_mh_dx_order d on d.obs_group_id = t.obs_group_id
set t.diagnosis_order = concept_name(d.value_coded, @locale);
update temp_diagnoses set diagnosis = concept_name(diagnosis_concept_id, @locale);

select
    concat(@partition,"-",patient_id) patient_id,
    emr_id,
    concat(@partition,"-",encounter_id) encounter_id,
    encounter_type,
    encounter_datetime,
    encounter_location,
    date_entered,
    user_entered,
    encounter_provider,
    diagnosis_order,
    diagnosis
from temp_diagnoses;
