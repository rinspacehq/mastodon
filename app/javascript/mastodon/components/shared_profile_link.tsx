import { FormattedMessage } from 'react-intl';

export const SharedProfileLink = () => (
  <a className='button' href='/me?edit=profile'>
    <FormattedMessage
      id='rinspace.profile.edit_shared'
      defaultMessage='Edit shared profile'
    />
  </a>
);
