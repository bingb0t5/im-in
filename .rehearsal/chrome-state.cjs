const os = require('node:os');
const { syncBuiltinESMExports } = require('node:module');
os.homedir = () => process.env.REHEARSAL_CHROME_STATE;
syncBuiltinESMExports();
