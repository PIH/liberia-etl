-- NOTE:  This script was copied over from an older script that has been uses as the export for years
-- If this starts to get slow, there are many performance improvements that can be made (functions/temp tables etc...) 
SET @locale = GLOBAL_PROPERTY_VALUE('default_locale', 'en');
set @partition = '${partitionNum}';
SELECT encounter_type_id INTO @enctype FROM encounter_type et WHERE uuid='55a0d3ea-a4d7-4e88-8f01-5aceb2d3c61b';

DROP TABLE IF EXISTS checkin_details;
CREATE TEMPORARY TABLE checkin_details (
patient_id             int,          
emr_id                 varchar(50),  
encounter_id           int,         
visit_id               int,
encounter_datetime     datetime,     
encounter_location     varchar(255), 
datetime_entered       datetime,     
user_entered           varchar(255), 
encounter_provider     varchar(255), 
reason_of_visit        varchar(255), 
referred_or_escorted   varchar(255), 
referred_by            varchar(255), 
escorting_person_name  text,         
escorting_person_phone text,
creator                int,
index_asc              int,
index_desc             int);        

-- location name joined; emr_id, user entered and provider filled below, not looked up per row (P6)
INSERT INTO checkin_details(patient_id,encounter_id, visit_id, encounter_datetime,encounter_location,datetime_entered,creator)
SELECT 
e.patient_id,
e.encounter_id,
e.visit_id,
e.encounter_datetime ,
l.name,
e.date_created,
e.creator
FROM encounter e
LEFT OUTER JOIN location l ON l.location_id = e.location_id
WHERE e.encounter_type=@enctype
AND e.voided = 0;

create index checkin_details_ei on checkin_details(encounter_id);
create index checkin_details_pi on checkin_details(patient_id);
create index checkin_details_ci on checkin_details(creator);

-- emr_id: each patient's preferred, latest non-voided identifier of the type, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6)
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = '0bc545e0-f401-11e4-b939-0800200c9a66');
drop temporary table if exists temp_checkin_emr_id;
create temporary table temp_checkin_emr_id (patient_id int primary key, emr_id varchar(50));
insert into temp_checkin_emr_id (patient_id)
select distinct patient_id from checkin_details;

drop temporary table if exists temp_checkin_identifier;
create temporary table temp_checkin_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_checkin_emr_id p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_checkin_emr_id p
set p.emr_id =
	(select i.identifier from temp_checkin_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update checkin_details t
inner join temp_checkin_emr_id p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id;

-- user entered: the encounter creator's name, as encounter_creator(), looked up once per creator (P6)
drop temporary table if exists temp_checkin_creator;
create temporary table temp_checkin_creator (creator int, user_entered text, index (creator));
insert into temp_checkin_creator (creator)
select distinct creator from checkin_details;
-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_checkin_creator_name;
create temporary table temp_checkin_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_checkin_creator);
update temp_checkin_creator c
set c.user_entered =
	(select n.user_name from temp_checkin_creator_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

update checkin_details t
inner join temp_checkin_creator c on c.creator = t.creator
set t.user_entered = c.user_entered;

-- provider: the encounter's first non-voided provider that has a non-voided name (lowest encounter_provider_id),
-- with that name's lowest person_name_id, as provider() picks them, found once (P6)
drop temporary table if exists temp_checkin_provider_name;
create temporary table temp_checkin_provider_name (provider_id int primary key, person_name_id int)
select pv.provider_id, min(pn.person_name_id) as person_name_id
from provider pv
inner join person_name pn on pn.person_id = pv.person_id and pn.voided = 0
group by pv.provider_id;

drop temporary table if exists temp_checkin_first_provider;
create temporary table temp_checkin_first_provider (encounter_id int primary key, encounter_provider_id int)
select ep.encounter_id, min(ep.encounter_provider_id) as encounter_provider_id
from encounter_provider ep
inner join checkin_details t on t.encounter_id = ep.encounter_id
inner join temp_checkin_provider_name n on n.provider_id = ep.provider_id
where ep.voided = 0
group by ep.encounter_id;

update checkin_details t
inner join temp_checkin_first_provider f on f.encounter_id = t.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
inner join temp_checkin_provider_name n on n.provider_id = ep.provider_id
inner join person_name pn on pn.person_name_id = n.person_name_id
set t.encounter_provider = concat(pn.given_name, ' ', pn.family_name);

set @reason_of_visit = concept_from_mapping('PIH','6189');
set @referred_or_escorted = concept_from_mapping('PIH','6547');
set @referred_by = concept_from_mapping('PIH','14494');
set @escorting_person_name = concept_from_mapping('PIH','11631');
set @escorting_person_phone = concept_from_mapping('PIH','2614');

-- each question's latest obs in the encounter (highest obs_id), so each UPDATE below matches one row (P10)
DROP TEMPORARY TABLE IF EXISTS temp_checkin_obs;
CREATE TEMPORARY TABLE temp_checkin_obs (encounter_id int, concept_id int, obs_id int, index (encounter_id, concept_id))
SELECT o.encounter_id, o.concept_id, max(o.obs_id) AS obs_id
FROM obs o
INNER JOIN checkin_details s ON s.encounter_id = o.encounter_id
WHERE o.concept_id in (@reason_of_visit, @referred_or_escorted, @referred_by, @escorting_person_name, @escorting_person_phone)
AND o.voided = 0
GROUP BY o.encounter_id, o.concept_id;

-- reason_of_visit
UPDATE checkin_details s
INNER JOIN temp_checkin_obs l ON l.encounter_id = s.encounter_id AND l.concept_id = @reason_of_visit
INNER JOIN obs o ON o.obs_id = l.obs_id
SET reason_of_visit= concept_name(o.value_coded, 'en');


-- referred_or_escorted
UPDATE checkin_details s
INNER JOIN temp_checkin_obs l ON l.encounter_id = s.encounter_id AND l.concept_id = @referred_or_escorted
INNER JOIN obs o ON o.obs_id = l.obs_id
SET referred_or_escorted= concept_name(o.value_coded, 'en');

-- referred_by
UPDATE checkin_details s
INNER JOIN temp_checkin_obs l ON l.encounter_id = s.encounter_id AND l.concept_id = @referred_by
INNER JOIN obs o ON o.obs_id = l.obs_id
SET referred_by= concept_name(o.value_coded, 'en');

-- escorting_person_name
UPDATE checkin_details s
INNER JOIN temp_checkin_obs l ON l.encounter_id = s.encounter_id AND l.concept_id = @escorting_person_name
INNER JOIN obs o ON o.obs_id = l.obs_id
SET escorting_person_name= o.value_text;

-- escorting_person_phone
UPDATE checkin_details s
INNER JOIN temp_checkin_obs l ON l.encounter_id = s.encounter_id AND l.concept_id = @escorting_person_phone
INNER JOIN obs o ON o.obs_id = l.obs_id
SET escorting_person_phone= o.value_text;

SELECT 
	emr_id,
	concat(@partition,"-",encounter_id) as encounter_id,
    concat(@partition,"-",patient_id)  as patient_id,
    concat(@partition,"-",visit_id)  as visit_id,
	encounter_datetime,
	encounter_location,
	datetime_entered,
	user_entered,
	encounter_provider,
	reason_of_visit,
	referred_or_escorted,
	referred_by,
	escorting_person_name,
	escorting_person_phone,
	index_asc,
	index_desc
FROM checkin_details
ORDER BY encounter_id desc;
