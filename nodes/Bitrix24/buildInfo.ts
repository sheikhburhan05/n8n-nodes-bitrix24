import packageJson from "../../package.json";

export const BITRIX24_BUILD_INFO = {
  packageName: packageJson.name,
  packageVersion: packageJson.version,
  marker: "LOCAL-DEV-BUILD",
};

export function logBitrix24BuildInfo(context: string): void {
  console.log(
    `[Bitrix24 ${BITRIX24_BUILD_INFO.marker}] ${context} | ` +
      `${BITRIX24_BUILD_INFO.packageName}@${BITRIX24_BUILD_INFO.packageVersion}`
  );
}
