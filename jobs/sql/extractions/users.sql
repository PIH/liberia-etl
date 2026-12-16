SET sql_safe_updates = 0;

DROP TEMPORARY TABLE IF EXISTS temp_users;

CREATE TEMPORARY TABLE temp_users (
    user_id             int,
    username            varchar(50),
    first_name          varchar(50),
    last_name           varchar(50),
    email               varchar(500),
    account_enabled     bit,
    created_date        datetime,
    created_by          varchar(50),
    provider_type       varchar(255),
    last_login_date     datetime,
    num_logins_recorded int,
    mfa_status          varchar(50),
    person_id           int,
    person_name_id      int,
    provider_role_id    int
);

-- usernames as username() (username, else system_id), joined rather than looked up per user (P6)
INSERT INTO temp_users(user_id, username, account_enabled, created_date, created_by, email, person_id)
SELECT      u.user_id,
            ifnull(u.username, u.system_id),
            if(u.retired, false, true),
            u.date_created,
            ifnull(c.username, c.system_id),
            u.email,
            u.person_id
FROM        users u
LEFT OUTER JOIN users c on c.user_id = u.creator
;

create index temp_users_pi on temp_users(person_id);

-- first and last name: the person's preferred, latest non-voided name, as person_given_name() and
-- person_family_name() pick it, from an indexed copy of the names (P6)
DROP TEMPORARY TABLE IF EXISTS temp_users_names;
CREATE TEMPORARY TABLE temp_users_names (index (person_id, preferred, date_created, person_name_id))
SELECT pn.person_id, pn.preferred, pn.date_created, pn.person_name_id
FROM person_name pn
WHERE pn.voided = 0
AND pn.person_id in (select person_id from temp_users);

UPDATE temp_users u
SET u.person_name_id =
    (select n.person_name_id from temp_users_names n
     where n.person_id = u.person_id
     order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

UPDATE temp_users u
INNER JOIN person_name pn on pn.person_name_id = u.person_name_id
SET u.first_name = pn.given_name,
    u.last_name = pn.family_name;

-- provider type: of the person's provider records, the newest non-retired one, picked from an indexed copy (P6)
DROP TEMPORARY TABLE IF EXISTS temp_users_providers;
CREATE TEMPORARY TABLE temp_users_providers (index (person_id, retired, provider_id))
SELECT p.person_id, p.retired, p.provider_id, p.provider_role_id
FROM provider p
WHERE p.person_id in (select person_id from temp_users);

UPDATE temp_users u
SET u.provider_role_id =
    (select p.provider_role_id from temp_users_providers p
     where p.person_id = u.person_id
     order by p.retired asc, p.provider_id desc limit 1);

-- provider_role_name() stays: it reads provider_role or providermanagement_provider_role, whichever exists,
-- which a join can't choose; it runs once per role
DROP TEMPORARY TABLE IF EXISTS temp_users_role_names;
CREATE TEMPORARY TABLE temp_users_role_names (provider_role_id int primary key, provider_role varchar(255));
INSERT INTO temp_users_role_names (provider_role_id)
SELECT DISTINCT provider_role_id FROM temp_users WHERE provider_role_id is not null;
UPDATE temp_users_role_names r SET r.provider_role = provider_role_name(r.provider_role_id);

create index temp_users_ri on temp_users(provider_role_id);
UPDATE temp_users u
INNER JOIN temp_users_role_names r on r.provider_role_id = u.provider_role_id
SET u.provider_type = r.provider_role;

-- last login and number of logins, as user_latest_login() and user_num_logins(), in one grouped pass (P6)
create index temp_users_ui on temp_users(user_id);
UPDATE temp_users u SET u.num_logins_recorded = 0;
UPDATE temp_users u
INNER JOIN (SELECT user_id, max(event_datetime) AS last_login_date, count(*) AS num_logins
    FROM authentication_event_log
    WHERE event_type = 'LOGIN_SUCCEEDED'
    GROUP BY user_id) l ON l.user_id = u.user_id
SET u.last_login_date = l.last_login_date,
    u.num_logins_recorded = l.num_logins;
-- as user_property_value(user_id, 'authentication.secondaryType', 'disabled'), joined (P6)
UPDATE temp_users u
LEFT OUTER JOIN user_property up on up.user_id = u.user_id and up.property = 'authentication.secondaryType'
SET u.mfa_status = if(up.property_value is null or up.property_value = '', 'disabled', up.property_value);
UPDATE temp_users u SET u.mfa_status = 'question' where u.mfa_status = 'secret';
UPDATE temp_users u SET u.mfa_status = 'authenticator' where u.mfa_status = 'totp';

ALTER TABLE temp_users DROP COLUMN user_id, DROP COLUMN person_id, DROP COLUMN person_name_id, DROP COLUMN provider_role_id;

-- Select all out of table
SELECT * FROM temp_users;