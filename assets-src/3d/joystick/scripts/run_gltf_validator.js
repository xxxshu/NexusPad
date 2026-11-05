const fs = require('fs');
const path = require('path');

const validatorPackage = process.env.NEXUSPAD_GLTF_VALIDATOR;
if (!validatorPackage) {
  throw new Error('Set NEXUSPAD_GLTF_VALIDATOR to the Khronos gltf-validator package index.js path.');
}
const validatorPath = path.resolve(validatorPackage);
if (!fs.existsSync(validatorPath)) {
  throw new Error('Khronos glTF Validator package is unavailable. Set NEXUSPAD_GLTF_VALIDATOR to its index.js path.');
}
const validator = require(validatorPath);
const glbPath = path.resolve(__dirname, '../../../../app/assets/3d/nexuspad_joystick.glb');
const reportPath = path.resolve(__dirname, '../reports/gltf-validator.json');

async function main() {
  const bytes = new Uint8Array(fs.readFileSync(glbPath));
  const report = await validator.validateBytes(bytes, {
    uri: glbPath,
    format: 'glb',
    maxIssues: 0,
    writeTimestamp: true,
  });
  fs.writeFileSync(reportPath, JSON.stringify(report, null, 2));
  const summary = report.issues && report.issues.numErrors !== undefined
    ? report.issues
    : {numErrors: 0, numWarnings: 0, numHints: 0};
  console.log(JSON.stringify({reportPath, validatorVersion: validator.version(), summary}));
  if (summary.numErrors > 0) process.exitCode = 1;
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
