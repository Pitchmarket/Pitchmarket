import { test } from 'node:test';
import assert from 'node:assert/strict';
import { seniorNationalTeam, parseNationalTeams } from '../import-players.js';

test('seniorNationalTeam reads football and soccer team names', () => {
  assert.equal(seniorNationalTeam('England national football team'), 'England');
  assert.equal(seniorNationalTeam('Brazil national association football team'), 'Brazil');
  assert.equal(seniorNationalTeam("Canada men's national soccer team"), 'Canada');
  assert.equal(seniorNationalTeam("United States men's national soccer team"), 'United States');
  assert.equal(seniorNationalTeam("Canada men's national under-17 soccer team"), null);
  assert.equal(seniorNationalTeam("Canada women's national soccer team"), null);
  assert.equal(seniorNationalTeam('Portugal national under-21 football team'), null);
});

test('parseNationalTeams keeps only senior spells, including Canada', () => {
  // Alphonso Davies' infobox, one field per line.
  const davies = [
    "| national_years1 = 2016", "| national_team1 = [[Canada men's national under-17 soccer team|Canada U17]]",
    "| national_years2 = 2016", "| national_team2 = [[Canada men's national under-20 soccer team|Canada U20]]",
    "| national_years3 = 2017–", "| national_team3 = [[Canada men's national soccer team|Canada]]",
  ].join('\n');
  assert.deepEqual(parseNationalTeams(davies), [{ country: 'Canada', start: 2017, end: null }]);

  // Stephen Eustáquio's infobox, several fields on one line.
  const eustaquio = [
    "| national_years1 = 2012 | national_team1 = [[Canada men's national under-17 soccer team|Canada U17]] | national_caps1 = ",
    "| national_years2 = 2017–2018 | national_team2 = [[Portugal national under-21 football team|Portugal U21]] | national_caps2 = 7",
    "| national_years3 = 2019– | national_team3 = [[Canada men's national soccer team|Canada]] | national_caps3 = 64",
  ].join('\n');
  assert.deepEqual(parseNationalTeams(eustaquio), [{ country: 'Canada', start: 2019, end: null }]);
});
