set @partition = '${partitionNum}';
set @primary_emr_id = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
select encounter_type_id  into @vitalsEncTypeId from encounter_type where uuid = '4fb47712-34a6-40d2-8ed3-e153abbd25b7';
select encounter_type_id  into @consultEncTypeId from encounter_type where uuid = '92fd09b4-5335-4f7e-9f63-b2a663fd09a6';
select encounter_type_id  into @ncdInitEncTypeId from encounter_type where uuid = 'ae06d311-1866-455b-8a64-126a9bd74171';
select encounter_type_id  into @ncdFollowEncTypeId from encounter_type where uuid = '5cbfd6a2-92d9-4ad0-b526-9d29bfe1d10c';
select encounter_type_id  into @ancInitEncTypeId from encounter_type where uuid = '00e5e810-90ec-11e8-9eb6-529269fb1459';
select encounter_type_id  into @ancFollowEncTypeId from encounter_type where uuid = '00e5e946-90ec-11e8-9eb6-529269fb1459';
select encounter_type_id  into @epilepsyInitEncTypeId from encounter_type where uuid = '7336a05e-4bd1-4e52-81c1-207697afc868';
select encounter_type_id  into @epilepsyFollowEncTypeId from encounter_type where uuid = '74e06462-243e-4fad-8d7c-0bb3921322f1';
select encounter_type_id  into @mhInitEncTypeId from encounter_type where uuid = 'fccd53c2-f802-439b-a7a2-2d680bd8b81b';
select encounter_type_id  into @mhFollowEncTypeId from encounter_type where uuid = 'a8584ab8-cc2a-11e5-9956-625662870761';
select encounter_type_id  into @specimenCollectionEncTypeId from encounter_type where uuid = '39C09928-0CAB-4DBA-8E48-39C631FA4286';

drop temporary table if exists temp_visits;
create temporary table temp_visits
(
patient_id               int,          
emr_id                   varchar(50),  
visit_id                 int,          
visit_date_started       datetime,     
visit_date_stopped       datetime,     
datetime_entered         datetime,     
visit_creator            int,          
user_entered             varchar(255), 
visit_type_id            int,          
visit_type               varchar(255), 
checkin_encounter_id     int,           
location_id              int,          
visit_location           varchar(255), 
mh_or_epilepsy_encounter boolean,      
ncd_encounter            boolean,      
anc_encounter            boolean,      
lab_collection_encounter boolean,      
vitals_encounter         boolean,      
consult_encounter        boolean,      
first_visit_this_year    boolean,      
number_of_encounters     int,          
index_asc                int,          
index_desc               int           
);

insert into temp_visits(patient_id, visit_id, visit_date_started, visit_date_stopped, datetime_entered, visit_type_id, visit_creator, location_id)
select patient_id, visit_id, date_started, date_stopped, date_created, visit_type_id, creator, location_id  
from visit v 
where v.voided = 0
and patient_id in (select patient_id from patient where voided=0);

create index temp_visits_vi on temp_visits(visit_id);
create index temp_visits_pi on temp_visits(patient_id);
create index temp_visits_ci on temp_visits(visit_creator);
create index temp_visits_li on temp_visits(location_id);
create index temp_visits_vti on temp_visits(visit_type_id);

-- emr_id
DROP TEMPORARY TABLE IF EXISTS temp_identifiers;
CREATE TEMPORARY TABLE temp_identifiers
(
patient_id						INT,
emr_id							VARCHAR(25)
);

INSERT INTO temp_identifiers(patient_id)
select distinct patient_id from temp_visits;

CREATE INDEX temp_identifiers_p ON temp_identifiers (patient_id);

-- each patient's preferred, latest non-voided primary identifier, as patient_identifier() picks it, from an
-- indexed copy of the identifiers rather than a lookup per patient (P6)
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id);
DROP TEMPORARY TABLE IF EXISTS temp_visits_identifier;
CREATE TEMPORARY TABLE temp_visits_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_identifiers p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_identifiers t
set t.emr_id =
	(select i.identifier from temp_visits_identifier i
	where i.patient_id = t.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_visits tv 
inner join temp_identifiers ti on ti.patient_id = tv.patient_id
set tv.emr_id = ti.emr_id;

-- visit type
update temp_visits t
inner join visit_type vt on vt.visit_type_id = t.visit_type_id
set t.visit_type = vt.name;

-- locations
update temp_visits tv 
inner join location l on l.location_id = tv.location_id
set tv.visit_location = l.name;

-- user entered
DROP TEMPORARY TABLE IF EXISTS temp_users;
CREATE TEMPORARY TABLE temp_users
(
creator						INT,
creator_name				VARCHAR(255)
);

INSERT INTO temp_users(creator)
select distinct visit_creator from temp_visits;

CREATE INDEX temp_users_c ON temp_users(creator);

-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_users_name;
create temporary table temp_users_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_users);
update temp_users c
set c.creator_name =
	(select n.user_name from temp_users_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

update temp_visits tv 
inner join temp_users tu on tu.creator = tv.visit_creator
set tv.user_entered = tu.creator_name;

-- grouped once (P6); visits with no encounters keep 0
update temp_visits tv set number_of_encounters = 0;

update temp_visits tv
inner join (select e.visit_id, count(*) as encounter_count
	from encounter e
	where e.voided = 0
	and e.visit_id is not null
	group by e.visit_id) c on c.visit_id = tv.visit_id
set tv.number_of_encounters = c.encounter_count;

-- encounter-type flags: one grouped pass over the visits' encounters, one row per visit (P6, P10); a flag is
-- 1 if the visit has such an encounter, otherwise left null as before
update temp_visits tv
inner join (select e.visit_id,
		max(e.encounter_type = @vitalsEncTypeId) as vitals,
		max(e.encounter_type in (@mhInitEncTypeId, @mhFollowEncTypeId, @epilepsyInitEncTypeId, @epilepsyFollowEncTypeId)) as mh_or_epilepsy,
		max(e.encounter_type in (@ncdInitEncTypeId, @ncdFollowEncTypeId)) as ncd,
		max(e.encounter_type in (@ancInitEncTypeId, @ancFollowEncTypeId)) as anc,
		max(e.encounter_type = @consultEncTypeId) as consult,
		max(e.encounter_type = @specimenCollectionEncTypeId) as lab_collection
	from encounter e
	where e.voided = 0
	and e.visit_id is not null
	group by e.visit_id) f on f.visit_id = tv.visit_id
set tv.vitals_encounter = if(f.vitals = 1, 1, null),
	tv.mh_or_epilepsy_encounter = if(f.mh_or_epilepsy = 1, 1, null),
	tv.ncd_encounter = if(f.ncd = 1, 1, null),
	tv.anc_encounter = if(f.anc = 1, 1, null),
	tv.consult_encounter = if(f.consult = 1, 1, null),
	tv.lab_collection_encounter = if(f.lab_collection = 1, 1, null);

drop temporary table if exists temp_visits_dates;
create temporary table temp_visits_dates
select patient_id, visit_id, visit_date_started from temp_visits;

create index temp_visits_dates_c1 on temp_visits_dates(patient_id,visit_date_started);

update temp_visits tv 
set tv.first_visit_this_year = 1
where not EXISTS 
	(select 1 from temp_visits_dates vd 
	where vd.patient_id = tv.patient_id
	and vd.visit_date_started < tv.visit_date_started
	and YEAR(vd.visit_date_started) = YEAR(tv.visit_date_started)
	and vd.visit_id <> tv.visit_id);

select
concat(@partition,"-",patient_id) as patient_id,
emr_id,
concat(@partition,"-",visit_id) as visit_id,
visit_date_started,
visit_date_stopped,
datetime_entered,
user_entered,
visit_type,
visit_location,
mh_or_epilepsy_encounter,
ncd_encounter,
anc_encounter,
lab_collection_encounter,
vitals_encounter,
consult_encounter,
first_visit_this_year,
number_of_encounters,
index_asc,
index_desc
from temp_visits;
