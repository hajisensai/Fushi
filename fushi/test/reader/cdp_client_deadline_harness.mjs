// One way for a harness to get no answer from Chrome, by name (cdp_client_deadline_test.dart).
import { launchChromeDriver, resolveChrome } from '../../../tool/reader_pitch_headless/cdp_client.mjs';

if (!resolveChrome()) {
  console.log('NO_CHROME');
  process.exit(77);
}
const driver = await launchChromeDriver();
await driver.load('<p>x</p>');
if (process.argv[2] === 'never') {
  await driver.evalHere('new Promise(() => {})');
} else {
  const answer = driver.evalHere('new Promise(() => {})');
  // Neither command gets an answer itself.
  driver.send(process.argv[2]).catch(() => {});
  await answer;
}
